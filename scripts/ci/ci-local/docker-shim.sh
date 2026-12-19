#!/usr/bin/env bash
# Shim de `docker` SOLO para el oraculo local (scripts/ci/ci-local.sh): dentro del contenedor del runner no hay docker, y
# scripts/ci/start-seaweedfs.sh (el mismo del job) hace `docker run -d ... IMAGE server ...`, `docker inspect` y `docker logs`.
# Soporta exactamente eso: arranca `weed <args tras la imagen>` en segundo plano, con -v ORIGEN:DESTINO[:ro] copiado a DESTINO
# y --tmpfs/-p ignorados (el contenedor ya comparte la red del pod: 127.0.0.1:8333 es el del propio shard).
set -euo pipefail
S=/tmp/docker-shim; mkdir -p "$S"
cmd=${1:-}; shift || true
case "$cmd" in
  run)
    name="" ; mounts=()
    while [ $# -gt 0 ]; do
      case "$1" in
        -d) shift ;;
        --name) name=$2; shift 2 ;;
        -p|--tmpfs) shift 2 ;;
        -v) mounts+=("$2"); shift 2 ;;
        -*) echo "docker-shim: opcion no soportada: $1" >&2; exit 2 ;;
        *) break ;;
      esac
    done
    shift  # la imagen
    [ -n "$name" ] || { echo "docker-shim: falta --name" >&2; exit 2; }
    for m in "${mounts[@]:-}"; do
      [ -n "$m" ] || continue
      src=${m%%:*}; rest=${m#*:}; dst=${rest%%:*}
      mkdir -p "$(dirname "$dst")"; cp "$src" "$dst"
    done
    mkdir -p /data
    nohup weed "$@" > "$S/$name.log" 2>&1 &
    echo $! > "$S/$name.pid"
    echo "$name"
    ;;
  inspect)
    name=${*: -1}
    if [ -f "$S/$name.pid" ] && kill -0 "$(cat "$S/$name.pid")" 2>/dev/null; then echo true; else echo false; fi
    ;;
  logs) cat "$S/${*: -1}.log" ;;
  *) echo "docker-shim: subcomando no soportado: $cmd" >&2; exit 2 ;;
esac
