#!/usr/bin/env bash
# Roles IAM de las tareas ECS.
#  - AWS Academy Learner Lab: no se pueden crear roles, se usa el rol existente LabRole.
#  - Cuenta propia: se crea un rol de ejecucion (para ECR y CloudWatch) y un rol de tarea por
#    microservicio, cada uno con permiso SOLO sobre su propia tabla DynamoDB.
source "$(dirname "$0")/config.sh"
OUT="$STATE_DIR/roles.env"

LAB_ROLE_ARN="$(aws iam get-role --role-name LabRole --query Role.Arn --output text 2>/dev/null || true)"
# En Learner Lab la sesion es "assumed-role/voclabs/..." aunque get-role estuviera restringido
if [ -z "$LAB_ROLE_ARN" ] && aws sts get-caller-identity --query Arn --output text | grep -q voclabs; then
  LAB_ROLE_ARN="arn:aws:iam::$ACCOUNT_ID:role/LabRole"
fi

if [ -n "$LAB_ROLE_ARN" ]; then
  log "AWS Academy detectado: se usara $LAB_ROLE_ARN"
  {
    echo "EXECUTION_ROLE_ARN=$LAB_ROLE_ARN"
    for s in "${SERVICES[@]}"; do echo "TASK_ROLE_ARN_$(key_of "$s")=$LAB_ROLE_ARN"; done
  } > "$OUT"
  cat "$OUT"
  exit 0
fi

TRUST="file://$AWS_DIR/iam/ecs-tasks-trust-policy.json"

ensure_role() {  # nombre -> imprime ARN
  aws iam get-role --role-name "$1" --query Role.Arn --output text 2>/dev/null ||
    aws iam create-role --role-name "$1" --assume-role-policy-document "$TRUST" --query Role.Arn --output text
}

log "Rol de ejecucion (descargar imagenes de ECR y escribir logs en CloudWatch)"
EXEC_ARN="$(ensure_role microservicios-ecs-execution-role)"
aws iam attach-role-policy --role-name microservicios-ecs-execution-role \
  --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
echo "EXECUTION_ROLE_ARN=$EXEC_ARN" > "$OUT"

for s in "${SERVICES[@]}"; do
  role="$s-task-role"
  t="$(table_of "$s")"
  log "Rol de tarea $role -> solo $t"
  arn="$(ensure_role "$role")"
  sed -e "s|__REGION__|$AWS_REGION|g" -e "s|__ACCOUNT_ID__|$ACCOUNT_ID|g" -e "s|__TABLE__|$t|g" \
    "$AWS_DIR/iam/dynamodb-table-policy.json" > "$STATE_DIR/policy-$s.json"
  aws iam put-role-policy --role-name "$role" --policy-name "dynamodb-$t" \
    --policy-document "file://$STATE_DIR/policy-$s.json"
  echo "TASK_ROLE_ARN_$(key_of "$s")=$arn" >> "$OUT"
done

echo "Esperando a que IAM propague los roles..."
sleep 15
cat "$OUT"
