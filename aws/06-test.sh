#!/usr/bin/env bash
# Parte 5: pruebas CRUD contra las APIs desplegadas en Fargate y consulta directa a DynamoDB.
source "$(dirname "$0")/config.sh"
[ -f "$STATE_DIR/endpoints.env" ] || "$AWS_DIR/05-endpoints.sh"
source "$STATE_DIR/endpoints.env"

req() {  # metodo url [json]
  printf '\033[0;33m%s %s\033[0m %s\n' "$1" "$2" "${3:-}"
  if [ -n "${3:-}" ]; then
    curl -s -w '   -> HTTP %{http_code}\n' -X "$1" "$2" -H 'Content-Type: application/json' -d "$3"
  else
    curl -s -w '   -> HTTP %{http_code}\n' -X "$1" "$2"
  fi
}
field() { python3 -c "import sys,json; print(json.load(sys.stdin)['$1'])"; }

STAMP="$(date +%s)"
EMAIL="demo$STAMP@mail.com"

log "Health checks (motor de datos de cada API)"
for u in "$URL_users" "$URL_auth" "$URL_orders" "$URL_products"; do req GET "$u/health"; done

log "Users API (Python) -> users_table"
USER_ID="$(curl -s -X POST "$URL_users/users" -H 'Content-Type: application/json' \
  -d "{\"name\":\"Ana\",\"email\":\"$EMAIL\",\"password\":\"123\"}" | field id)"
echo "Usuario creado con id $USER_ID"
req GET "$URL_users/users"
req GET "$URL_users/users/$USER_ID"
req PUT "$URL_users/users/$USER_ID" '{"name":"Ana Maria"}'

log "Products API (JavaScript) -> products_table"
PRODUCT_ID="$(curl -s -X POST "$URL_products/products" -H 'Content-Type: application/json' \
  -d '{"name":"Mouse","price":25.5,"description":"Inalambrico","stock":10}' | field id)"
echo "Producto creado con id $PRODUCT_ID"
req GET "$URL_products/products"
req PUT "$URL_products/products/$PRODUCT_ID" '{"stock":7}'

log "Auth API (Java) -> auth_table (consulta Users API por Service Connect)"
req POST "$URL_auth/login" "{\"email\":\"$EMAIL\",\"password\":\"123\"}"
req POST "$URL_auth/login" "{\"email\":\"$EMAIL\",\"password\":\"incorrecta\"}"
req GET "$URL_auth/logins"

log "Orders API (Go) -> orders_table (consulta Users y Products por Service Connect)"
ORDER_ID="$(curl -s -X POST "$URL_orders/orders" -H 'Content-Type: application/json' \
  -d "{\"user_id\":$USER_ID,\"product_id\":$PRODUCT_ID,\"quantity\":3}" | field id)"
echo "Pedido creado con id $ORDER_ID (total = 25.5 x 3)"
req GET "$URL_orders/orders/$ORDER_ID"
req PUT "$URL_orders/orders/$ORDER_ID" '{"status":"enviado"}'
req GET "$URL_orders/orders"

log "DELETE (se crea y elimina un producto temporal)"
TMP_ID="$(curl -s -X POST "$URL_products/products" -H 'Content-Type: application/json' -d '{"name":"Temporal","price":1}' | field id)"
req DELETE "$URL_products/products/$TMP_ID"
req GET "$URL_products/products/$TMP_ID"

log "Datos guardados en DynamoDB (consulta directa con AWS CLI)"
for s in "${SERVICES[@]}"; do
  t="$(table_of "$s")"
  echo "--- $t"
  aws dynamodb scan --table-name "$t" --filter-expression "id > :z" \
    --expression-attribute-values '{":z":{"N":"0"}}' --query 'Items' --output json | python3 -c '
import sys, json
for it in json.load(sys.stdin):
    print({k: list(v.values())[0] for k, v in sorted(it.items())})'
done
