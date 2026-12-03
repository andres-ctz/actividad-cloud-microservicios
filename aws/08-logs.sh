#!/usr/bin/env bash
# Registros de ejecucion en CloudWatch Logs.
#   ./aws/08-logs.sh                 -> ultimos 30 min de los 4 servicios
#   ./aws/08-logs.sh orders-api -f   -> seguir en vivo un servicio
source "$(dirname "$0")/config.sh"

if [ $# -gt 0 ]; then
  s="$1"; shift
  aws logs tail "/ecs/$s" --since 30m "$@"
  exit 0
fi
for s in "${SERVICES[@]}"; do
  log "/ecs/$s"
  aws logs tail "/ecs/$s" --since 30m
done
