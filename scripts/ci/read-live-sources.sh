#!/usr/bin/env bash
# Lee (solo lectura: ecs describe-services / describe-task-definition) las versiones VIVAS de las fuentes que el motor
# registra en run_claimed/run_closed y las publica como salidas de GitHub Actions:
#   rails_git_sha    = tag (40 hex) de la imagen viva del servicio `api` (standar-api; el tag es el SHA del commit de Rails)
#   gateway_version  = digest (sha256:<64 hex>) de la imagen viva del servicio `gateway` (sin SHA en el tag)
# Falla (sin escribir salidas) si falta o no tiene el formato. Nunca imprime la imagen completa (cuenta/registro).
# Entorno: CLUSTER (obligatorio), GITHUB_OUTPUT; opcionales API_SERVICE (api) y GATEWAY_SERVICE (gateway).
set -euo pipefail
cluster=${CLUSTER:?falta CLUSTER}
api_svc=${API_SERVICE:-api}; gw_svc=${GATEWAY_SERVICE:-gateway}
out=${GITHUB_OUTPUT:?falta GITHUB_OUTPUT}

live_image() { # servicio -> imagen del primer contenedor de la TD viva del servicio
  local svc=$1 td img
  td=$(aws ecs describe-services --cluster "$cluster" --services "$svc" --query 'services[0].taskDefinition' --output text)
  { [ -n "$td" ] && [ "$td" != None ]; } || { echo "::error::servicio $svc sin task definition viva"; return 1; }
  img=$(aws ecs describe-task-definition --task-definition "$td" --query 'taskDefinition.containerDefinitions[0].image' --output text)
  { [ -n "$img" ] && [ "$img" != None ]; } || { echo "::error::TD viva de $svc sin imagen"; return 1; }
  printf '%s' "$img"
}

api_img=$(live_image "$api_svc")
gw_img=$(live_image "$gw_svc")
rails_sha=${api_img##*:}
[[ "$api_img" == *:* && "$rails_sha" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::la imagen viva de $api_svc no lleva tag de 40 hex (SHA de Rails)"; exit 1; }
gw_digest=${gw_img##*@}
[[ "$gw_img" == *@* && "$gw_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "::error::la imagen viva de $gw_svc no esta referida por digest sha256:<64 hex>"; exit 1; }
{ echo "rails_git_sha=$rails_sha"; echo "gateway_version=$gw_digest"; } >> "$out"
echo "ok: fuentes vivas leidas (rails_git_sha=$rails_sha, gateway_version=$gw_digest)"
