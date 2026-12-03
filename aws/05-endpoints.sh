#!/usr/bin/env bash
# Muestra el estado de los servicios Fargate y la IP publica de cada API.
# La IP cambia cada vez que se reemplaza una tarea: vuelve a ejecutar este script despues.
source "$(dirname "$0")/config.sh"

log "Servicios en el cluster $CLUSTER"
aws ecs describe-services --cluster "$CLUSTER" --services "${SERVICES[@]}" \
  --query 'services[].{Servicio:serviceName,Estado:status,Tipo:launchType,Deseadas:desiredCount,Ejecutando:runningCount,TaskDef:taskDefinition}' \
  --output table

OUT="$STATE_DIR/endpoints.env"
: > "$OUT"
log "URLs publicas"
for s in "${SERVICES[@]}"; do
  task="$(aws ecs list-tasks --cluster "$CLUSTER" --service-name "$s" --desired-status RUNNING --query 'taskArns[0]' --output text)"
  if [ "$task" = "None" ]; then echo "$s: sin tareas en ejecucion"; continue; fi
  eni="$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$task" \
    --query "tasks[0].attachments[?type=='ElasticNetworkInterface'].details[] | [?name=='networkInterfaceId'].value | [0]" --output text)"
  ip="$(aws ec2 describe-network-interfaces --network-interface-ids "$eni" \
    --query 'NetworkInterfaces[0].Association.PublicIp' --output text)"
  url="http://$ip:$(port_of "$s")"
  printf '%-14s %s   (tarea %s)\n' "$s" "$url" "${task##*/}"
  echo "URL_$(key_of "$s")=$url" >> "$OUT"
done
echo
echo "Guardado en $OUT"
