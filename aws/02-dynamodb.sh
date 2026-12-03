#!/usr/bin/env bash
# Parte 4 (Opcion B): una tabla DynamoDB independiente por microservicio.
# Clave de particion: id (Number). Modo de pago por solicitud (sin capacidad reservada).
source "$(dirname "$0")/config.sh"

for s in "${SERVICES[@]}"; do
  t="$(table_of "$s")"
  if aws dynamodb describe-table --table-name "$t" >/dev/null 2>&1; then
    echo "Tabla $t ya existe"
  else
    log "Creando tabla $t para $s"
    aws dynamodb create-table \
      --table-name "$t" \
      --attribute-definitions AttributeName=id,AttributeType=N \
      --key-schema AttributeName=id,KeyType=HASH \
      --billing-mode PAY_PER_REQUEST \
      --tags Key=microservicio,Value="$s" \
      --query 'TableDescription.TableArn' --output text
  fi
  aws dynamodb wait table-exists --table-name "$t"
done

log "Tablas DynamoDB"
for s in "${SERVICES[@]}"; do
  aws dynamodb describe-table --table-name "$(table_of "$s")" \
    --query 'Table.{Tabla:TableName,Estado:TableStatus,Clave:KeySchema[0].AttributeName,Items:ItemCount}' --output table
done
