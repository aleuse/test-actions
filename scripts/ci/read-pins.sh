#!/usr/bin/env bash
# Lee y valida ci/pins.env SIN ejecutarlo (parser propio: nada de `source`). Uso: read-pins.sh [fichero]
# Escribe en $GITHUB_OUTPUT (si existe): gateway_sha, agents_sha, staging_agents_sha, auto_deploy, expected_digest; y las imprime en stdout.
# AIOS_STAGING_AGENTS_SHA es opcional (si falta o esta vacio, staging_agents_sha = agents_sha).
# Falla (rc 1) ante: fichero ausente, clave desconocida/duplicada/ausente, SHA que no sea 40 hex minusculas,
# AIOS_AUTO_DEPLOY distinto de true|false, digest esperado distinto de vacio o sha256:<64 hex>.
set -euo pipefail
f="${1:-$(cd "$(dirname "$0")/../.." && pwd)/ci/pins.env}"
[ -f "$f" ] || { echo "::error::no existe $f"; exit 1; }
gateway="" agents="" staging_agents="" deploy="" digest="" seen=""
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in ''|'#'*) continue ;; esac
  [[ "$line" =~ ^(AIOS_[A-Z_]+)=([^[:space:]]*)$ ]] || { echo "::error::linea invalida en $f (se espera KEY=VALOR sin espacios)"; exit 1; }
  k="${BASH_REMATCH[1]}" v="${BASH_REMATCH[2]}"
  case " $seen " in *" $k "*) echo "::error::clave duplicada: $k"; exit 1 ;; esac
  seen="$seen $k"
  case "$k" in
    AIOS_GATEWAY_SHA) gateway=$v ;;
    AIOS_AGENTS_SHA) agents=$v ;;
    AIOS_STAGING_AGENTS_SHA) staging_agents=$v ;;
    AIOS_AUTO_DEPLOY) deploy=$v ;;
    AIOS_EXPECTED_IMAGE_DIGEST) digest=$v ;;
    *) echo "::error::clave desconocida en $f: $k"; exit 1 ;;
  esac
done < "$f"
for k in AIOS_GATEWAY_SHA AIOS_AGENTS_SHA AIOS_AUTO_DEPLOY AIOS_EXPECTED_IMAGE_DIGEST; do
  case " $seen " in *" $k "*) ;; *) echo "::error::falta $k en $f"; exit 1 ;; esac
done
sha() { [[ "$2" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::$1 no es un SHA completo de 40 hex en minusculas"; exit 1; }; }
sha AIOS_GATEWAY_SHA "$gateway"
sha AIOS_AGENTS_SHA "$agents"
# Opcional: bundle de standar-agents solo para el deploy a staging (vacio = usar AIOS_AGENTS_SHA).
[ -z "$staging_agents" ] && staging_agents=$agents
sha AIOS_STAGING_AGENTS_SHA "$staging_agents"
[[ "$deploy" =~ ^(true|false)$ ]] || { echo "::error::AIOS_AUTO_DEPLOY debe ser true o false"; exit 1; }
[[ -z "$digest" || "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "::error::AIOS_EXPECTED_IMAGE_DIGEST debe estar vacio o ser sha256:<64 hex>"; exit 1; }
out="gateway_sha=$gateway
agents_sha=$agents
staging_agents_sha=$staging_agents
auto_deploy=$deploy
expected_digest=$digest"
echo "$out"
if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$out" >> "$GITHUB_OUTPUT"; fi
