#!/usr/bin/env bash
# Elimina TODOS los recursos creados para la actividad (evita costos).
source "$(dirname "$0")/config.sh"
set +e   # seguir aunque algun recurso ya no exista

read -r -p "Se eliminaran servicios, cluster, tablas DynamoDB (con sus datos), repositorios ECR y logs. Continuar? [s/N] " ok
[ "$ok" = "s" ] || [ "$ok" = "S" ] || exit 0

log "Servicios ECS"
for s in "${SERVICES[@]}"; do
  aws ecs delete-service --cluster "$CLUSTER" --service "$s" --force --query 'service.serviceName' --output text
done
aws ecs wait services-inactive --cluster "$CLUSTER" --services "${SERVICES[@]}"

log "Definiciones de tarea"
for s in "${SERVICES[@]}"; do
  for td in $(aws ecs list-task-definitions --family-prefix "$s" --query 'taskDefinitionArns[]' --output text); do
    aws ecs deregister-task-definition --task-definition "$td" >/dev/null && echo "desregistrada $td"
  done
done

log "Cluster y namespace de Service Connect"
aws ecs delete-cluster --cluster "$CLUSTER" --query 'cluster.clusterName' --output text
NS_ID="$(aws servicediscovery list-namespaces --query "Namespaces[?Name=='$NAMESPACE'].Id | [0]" --output text)"
if [ "$NS_ID" != "None" ] && [ -n "$NS_ID" ]; then
  for sid in $(aws servicediscovery list-services --filters Name=NAMESPACE_ID,Values="$NS_ID" --query 'Services[].Id' --output text); do
    aws servicediscovery delete-service --id "$sid"
  done
  aws servicediscovery delete-namespace --id "$NS_ID" --query OperationId --output text
fi

log "Tablas DynamoDB"
for s in "${SERVICES[@]}"; do
  aws dynamodb delete-table --table-name "$(table_of "$s")" --query 'TableDescription.TableName' --output text
done

log "Repositorios ECR"
for s in "${SERVICES[@]}"; do
  aws ecr delete-repository --repository-name "$s" --force --query 'repository.repositoryName' --output text
done

log "Grupos de logs"
for s in "${SERVICES[@]}"; do aws logs delete-log-group --log-group-name "/ecs/$s" && echo "/ecs/$s"; done

log "Grupo de seguridad (espera a que se liberen las interfaces de red)"
SG_ID="$(aws ec2 describe-security-groups --filters Name=group-name,Values="$SG_NAME" --query 'SecurityGroups[0].GroupId' --output text)"
if [ "$SG_ID" != "None" ]; then
  for i in $(seq 1 12); do
    aws ec2 delete-security-group --group-id "$SG_ID" 2>/dev/null && { echo "eliminado $SG_ID"; break; }
    sleep 10
  done
fi

log "Roles IAM propios (no aplica en AWS Academy)"
if aws iam get-role --role-name microservicios-ecs-execution-role >/dev/null 2>&1; then
  aws iam detach-role-policy --role-name microservicios-ecs-execution-role \
    --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
  aws iam delete-role --role-name microservicios-ecs-execution-role
  for s in "${SERVICES[@]}"; do
    aws iam delete-role-policy --role-name "$s-task-role" --policy-name "dynamodb-$(table_of "$s")"
    aws iam delete-role --role-name "$s-task-role"
  done
fi

rm -rf "$STATE_DIR"
log "Listo. Revisa la consola de AWS para confirmar que no queda nada."
