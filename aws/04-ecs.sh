#!/usr/bin/env bash
# Parte 3: cluster ECS, grupos de logs, red, definiciones de tarea y 4 servicios Fargate.
# Los servicios se encuentran entre si con ECS Service Connect usando los mismos nombres
# que en Docker Compose (http://users-api:8000, http://products-api:8003).
source "$(dirname "$0")/config.sh"
[ -f "$STATE_DIR/roles.env" ] || { echo "Falta $STATE_DIR/roles.env: ejecuta primero ./aws/03-iam.sh"; exit 1; }
source "$STATE_DIR/roles.env"

log "Grupos de logs en CloudWatch"
for s in "${SERVICES[@]}"; do
  aws logs create-log-group --log-group-name "/ecs/$s" 2>/dev/null && echo "/ecs/$s creado" || echo "/ecs/$s ya existe"
  aws logs put-retention-policy --log-group-name "/ecs/$s" --retention-in-days 7
done

log "Cluster ECS $CLUSTER (namespace Service Connect: $NAMESPACE)"
aws ecs create-cluster --cluster-name "$CLUSTER" \
  --service-connect-defaults namespace="$NAMESPACE" \
  --query 'cluster.{Cluster:clusterName,Estado:status}' --output table

log "Red: VPC por defecto, subredes publicas y grupo de seguridad"
VPC_ID="$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)"
if [ "$VPC_ID" = "None" ]; then
  # Algunas cuentas no tienen VPC por defecto: se crea (gratis, con subredes publicas en cada zona)
  echo "No hay VPC por defecto en $AWS_REGION: creandola"
  VPC_ID="$(aws ec2 create-default-vpc --query Vpc.VpcId --output text)"
  aws ec2 wait vpc-available --vpc-ids "$VPC_ID"
  sleep 10   # las subredes por defecto tardan unos segundos en aparecer
fi
# us-east-1e no admite Fargate, por eso se excluye
SUBNETS="$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" Name=default-for-az,Values=true \
  --query "Subnets[?AvailabilityZone!='us-east-1e'].SubnetId" --output text | tr '\t' ',')"

SG_ID="$(aws ec2 describe-security-groups --filters Name=vpc-id,Values="$VPC_ID" Name=group-name,Values="$SG_NAME" \
  --query 'SecurityGroups[0].GroupId' --output text)"
if [ "$SG_ID" = "None" ]; then
  SG_ID="$(aws ec2 create-security-group --group-name "$SG_NAME" --vpc-id "$VPC_ID" \
    --description "Acceso a las APIs de microservicios (8000-8003)" --query GroupId --output text)"
  # Acceso externo a las cuatro APIs (y trafico entre servicios)
  aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --protocol tcp --port 8000-8003 --cidr 0.0.0.0/0 >/dev/null
fi
echo "VPC=$VPC_ID  SUBNETS=$SUBNETS  SG=$SG_ID"
printf 'VPC_ID=%s\nSUBNETS=%s\nSG_ID=%s\n' "$VPC_ID" "$SUBNETS" "$SG_ID" > "$STATE_DIR/network.env"

NETWORK="awsvpcConfiguration={subnets=[$SUBNETS],securityGroups=[$SG_ID],assignPublicIp=ENABLED}"

for s in "${SERVICES[@]}"; do
  log "Definicion de tarea y servicio: $s"
  role_var="TASK_ROLE_ARN_$(key_of "$s")"
  sed -e "s|__ACCOUNT_ID__|$ACCOUNT_ID|g" -e "s|__REGION__|$AWS_REGION|g" \
      -e "s|__EXECUTION_ROLE_ARN__|$EXECUTION_ROLE_ARN|g" -e "s|__TASK_ROLE_ARN__|${!role_var}|g" \
      "$AWS_DIR/task-definitions/$s.json" > "$STATE_DIR/taskdef-$s.json"
  TD_ARN="$(aws ecs register-task-definition --cli-input-json "file://$STATE_DIR/taskdef-$s.json" \
    --query taskDefinition.taskDefinitionArn --output text)"
  echo "Task definition: $TD_ARN"

  port="$(port_of "$s")"
  SC="{\"enabled\":true,\"namespace\":\"$NAMESPACE\",\"services\":[{\"portName\":\"$s\",\"discoveryName\":\"$s\",\"clientAliases\":[{\"port\":$port,\"dnsName\":\"$s\"}]}]}"

  status="$(aws ecs describe-services --cluster "$CLUSTER" --services "$s" --query 'services[0].status' --output text 2>/dev/null || true)"
  if [ "$status" = "ACTIVE" ]; then
    aws ecs update-service --cluster "$CLUSTER" --service "$s" --task-definition "$TD_ARN" \
      --desired-count 1 --network-configuration "$NETWORK" --service-connect-configuration "$SC" \
      --force-new-deployment --query 'service.serviceName' --output text
  else
    aws ecs create-service --cluster "$CLUSTER" --service-name "$s" --task-definition "$TD_ARN" \
      --desired-count 1 --launch-type FARGATE --platform-version LATEST \
      --network-configuration "$NETWORK" --service-connect-configuration "$SC" \
      --query 'service.serviceName' --output text
  fi
done

log "Esperando a que los 4 servicios esten estables (puede tardar 3-6 minutos)..."
aws ecs wait services-stable --cluster "$CLUSTER" --services "${SERVICES[@]}"

"$AWS_DIR/05-endpoints.sh"
