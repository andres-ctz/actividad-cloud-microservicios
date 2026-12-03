#!/usr/bin/env bash
# Parte 2: crea un repositorio ECR por microservicio, construye, etiqueta y sube las 4 imagenes.
source "$(dirname "$0")/config.sh"

log "Autenticando Docker en Amazon ECR ($ECR_REGISTRY)"
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$ECR_REGISTRY"

for s in "${SERVICES[@]}"; do
  log "$s"
  if aws ecr describe-repositories --repository-names "$s" >/dev/null 2>&1; then
    echo "Repositorio $s ya existe"
  else
    aws ecr create-repository --repository-name "$s" \
      --image-scanning-configuration scanOnPush=true \
      --query 'repository.repositoryUri' --output text
  fi
  docker build --platform linux/amd64 -t "$s:latest" "$ROOT_DIR/$s"
  docker tag "$s:latest" "$ECR_REGISTRY/$s:latest"
  docker push "$ECR_REGISTRY/$s:latest"
done

log "Verificacion: imagenes disponibles en ECR"
for s in "${SERVICES[@]}"; do
  aws ecr describe-images --repository-name "$s" \
    --query 'imageDetails[?imageTags].{Repositorio:repositoryName,Tags:join(`,`,imageTags),Subida:imagePushedAt,Bytes:imageSizeInBytes}' \
    --output table
done
