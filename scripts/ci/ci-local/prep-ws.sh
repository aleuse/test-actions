#!/usr/bin/env bash
# Dentro del contenedor del oraculo: equivalente a los pasos `actions/checkout` del job. Clona de verdad (con .git valido, sin
# worktrees ni enlaces a rutas del host) los tres repos en $GITHUB_WORKSPACE (/work) y los deja en los SHAs pedidos.
# Uso: prep-ws.sh <sha-os> <sha-gateway> <sha-agents>   (fuentes montadas de solo lectura en /src/{os.git,gateway,agents})
set -euo pipefail
os=${1:?} gw=${2:?} ag=${3:?}
ws=${GITHUB_WORKSPACE:-/work}
co() { # <fuente> <nombre> <sha>
  local tmp; tmp=$(mktemp -d)
  git clone -q --no-hardlinks "$1" "$tmp/r"
  git -C "$tmp/r" checkout -q --detach "$3"
  # Se copia sobre el destino (puede tener ya un punto de montaje, p. ej. target/): no se borra nada.
  mkdir -p "$ws/$2"; cp -a "$tmp/r/." "$ws/$2/"; rm -rf "$tmp"
  echo "checkout $2 @ $(git -C "$ws/$2" rev-parse --short=12 HEAD)"
}
co /src/os.git standar-ai-os "$os"
co /src/gateway standar-ai-gateway "$gw"
co /src/agents standar-agents "$ag"
