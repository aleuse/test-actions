#!/usr/bin/env bash
# Rellena los placeholders de una task definition de produccion (ecs/production/*.json) con valores de ENTORNO
# (variables de GitHub del environment production) y falla si queda algun <...> distinto de <IMAGE_NAME>, o si un valor
# no tiene el formato esperado. Nunca imprime los valores. Uso: render-prod-td.sh <origen.json> <destino.json>
# Entorno: APP_SECRET_ARN GATEWAY_ENDPOINT RAILS_ENDPOINT S3_BUCKET DB_HOST EXECUTION_ROLE_ARN [TASK_ROLE_ARN]
# MOTOR_GIT_SHA (github.sha), RAILS_GIT_SHA (tag de la imagen viva de api) y GATEWAY_VERSION (digest sha256:<64 hex> de la
# imagen viva del gateway); los dos ultimos los lee scripts/ci/read-live-sources.sh en deploy-production.yml.
# (TASK_ROLE_ARN solo si la TD lo pide). Sustitucion por expansion de bash (sin sed): los valores no se interpretan.
set -euo pipefail
src=${1:?falta origen}; dst=${2:?falta destino}
[ -f "$src" ] || { echo "::error::no existe $src"; exit 1; }
txt=$(cat "$src")
bad=0
need() { # nombre-placeholder variable regex
  local ph=$1 var=$2 re=$3 val
  if ! grep -qF "<$ph>" "$src"; then return 0; fi
  val=${!var:-}
  if [ -z "$val" ]; then echo "::error::falta $var (placeholder <$ph> en $src)"; bad=1; return 0; fi
  if ! [[ "$val" =~ $re ]]; then echo "::error::$var no tiene el formato esperado"; bad=1; return 0; fi
  txt=${txt//"<$ph>"/"$val"}
}
need APP_SECRET_ARN APP_SECRET_ARN '^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:[A-Za-z0-9/_+=.@-]+$'
need EXECUTION_ROLE_ARN EXECUTION_ROLE_ARN '^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$'
need TASK_ROLE_ARN TASK_ROLE_ARN '^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]+$'
# origen exacto http://host[:puerto] sin ruta: el cliente del gateway solo admite http privado (gateway_client.rs)
need GATEWAY_ENDPOINT GATEWAY_ENDPOINT '^http://[A-Za-z0-9.-]+(:[0-9]{1,5})?$'
need RAILS_ENDPOINT RAILS_ENDPOINT '^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$'
# bucket exacto de produccion (ecs/prod/README.md): ni staging ni otra region
need S3_BUCKET S3_BUCKET '^standar-data-production-us-east-1$'
need DB_HOST DB_HOST '^[A-Za-z0-9.-]+$'
# SHA de 40 hex (commit desplegado): trazabilidad en el log run_claimed/run_closed (AIOS_*_GIT_SHA)
need MOTOR_GIT_SHA MOTOR_GIT_SHA '^[0-9a-f]{40}$'
need RAILS_GIT_SHA RAILS_GIT_SHA '^[0-9a-f]{40}$'
# digest de la imagen del gateway (no tiene SHA en el tag): version verificable de AIOS_GATEWAY_VERSION
need GATEWAY_VERSION GATEWAY_VERSION '^sha256:[0-9a-f]{64}$'
[ "$bad" -eq 0 ] || exit 1
left=$(printf '%s' "$txt" | grep -o '<[^>]*>' | grep -v '^<IMAGE_NAME>$' || true)
if [ -n "$left" ]; then echo "::error::placeholders sin rellenar en $src: $left"; exit 1; fi
printf '%s\n' "$txt" > "$dst"
jq -e . "$dst" > /dev/null || { echo "::error::la TD renderizada no es JSON valido"; rm -f "$dst"; exit 1; }
echo "ok: $dst renderizada (valores no impresos)"
