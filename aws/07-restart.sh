#!/usr/bin/env bash
# Prueba de persistencia: reemplaza las tareas de los 4 servicios y comprueba que los datos siguen.
source "$(dirname "$0")/config.sh"
[ -f "$STATE_DIR/endpoints.env" ] && source "$STATE_DIR/endpoints.env"

count() { curl -s "$1" | python3 -c 'import sys,json; print(len(json.load(sys.stdin)))' 2>/dev/null || echo "?"; }

if [ -n "${URL_users:-}" ]; then
  log "Antes del reinicio"
  echo "usuarios=$(count "$URL_users/users") productos=$(count "$URL_products/products") pedidos=$(count "$URL_orders/orders") logins=$(count "$URL_auth/logins")"
  echo "Tareas actuales:"
  for s in "${SERVICES[@]}"; do aws ecs list-tasks --cluster "$CLUSTER" --service-name "$s" --query 'taskArns[0]' --output text; done
fi

log "Reemplazando las tareas (force-new-deployment)"
for s in "${SERVICES[@]}"; do
  aws ecs update-service --cluster "$CLUSTER" --service "$s" --force-new-deployment --query 'service.serviceName' --output text
done
echo "Esperando a que las nuevas tareas esten estables..."
aws ecs wait services-stable --cluster "$CLUSTER" --services "${SERVICES[@]}"

"$AWS_DIR/05-endpoints.sh"
source "$STATE_DIR/endpoints.env"

log "Despues del reinicio (tareas nuevas, IPs nuevas, mismos datos)"
echo "usuarios=$(count "$URL_users/users") productos=$(count "$URL_products/products") pedidos=$(count "$URL_orders/orders") logins=$(count "$URL_auth/logins")"
curl -s "$URL_users/users"; echo
curl -s "$URL_orders/orders"; echo
