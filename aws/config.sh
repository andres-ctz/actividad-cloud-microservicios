#!/usr/bin/env bash
# Configuracion comun de todos los scripts de despliegue.
# Se puede cambiar cualquier valor exportando la variable antes de ejecutar, por ejemplo:
#   AWS_REGION=us-west-2 ./aws/01-ecr.sh
set -euo pipefail

export AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
export AWS_PAGER=""

CLUSTER="${CLUSTER:-microservicios-cluster}"
NAMESPACE="${NAMESPACE:-microservicios}"      # namespace de ECS Service Connect (DNS interno)
SG_NAME="${SG_NAME:-microservicios-sg}"
SERVICES=(users-api products-api auth-api orders-api)

AWS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$AWS_DIR")"
STATE_DIR="$AWS_DIR/.state"                    # archivos generados (ignorados por git)
mkdir -p "$STATE_DIR"

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
ECR_REGISTRY="$ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com"

port_of()  { case "$1" in users-api) echo 8000;; auth-api) echo 8001;; orders-api) echo 8002;; products-api) echo 8003;; esac; }
table_of() { echo "${1%-api}_table"; }       # users-api -> users_table
key_of()   { echo "${1%-api}"; }             # users-api -> users
log()      { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
