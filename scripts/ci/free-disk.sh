#!/usr/bin/env bash
# CI: libera disco del runner de GitHub (~13 GB libres de 72 GB: compilar el workspace + cachear `target` lo llenaba y
# fallaba con `linking with cc failed ... No space left on device`). Borra toolchains que el CI no usa, en paralelo.
# Duracion medida 30-135 s segun el runner: en los jobs que compilan se lanza en SEGUNDO PLANO (--background, justo tras el
# checkout) y se espera (--wait) antes de la cache/compilacion, solapandolo con pines, checkouts y rustup.
# FREE_DISK_DRY_RUN=1 solo imprime. Uso: free-disk.sh [--background | --wait]
set -euo pipefail
dirs=(/usr/share/dotnet /opt/ghc /usr/local/lib/android /usr/local/share/boost /opt/hostedtoolcache/CodeQL /usr/local/.ghcup /usr/share/swift)
tmp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
done_file="$tmp/free-disk.done"
mode=${1:-}
rm_all() {
  for d in "${dirs[@]}"; do
    [ -e "$d" ] && { sudo rm -rf "$d" & }
  done
  wait
}
case "$mode" in
  --background)
    df -h / | tail -1 | sed 's/^/antes:   /'
    if [ "${FREE_DISK_DRY_RUN:-0}" = 1 ]; then printf 'borraria: %s\n' "${dirs[*]}"; : > "$done_file"; exit 0; fi
    rm -f "$done_file"
    # setsid + nohup: sobrevive al fin del paso; el marcador se escribe aunque algun rm falle.
    detach=(nohup); command -v setsid > /dev/null 2>&1 && detach=(setsid nohup)
    "${detach[@]}" bash -c "$(declare -f rm_all); dirs=(${dirs[*]}); rm_all; : > '$done_file'" > /dev/null 2>&1 &
    ;;
  --wait)
    for _ in $(seq 1 600); do [ -e "$done_file" ] && break; sleep 1; done
    [ -e "$done_file" ] || { echo "free-disk: no termino en 600 s" >&2; exit 1; }
    df -h / | tail -1 | sed 's/^/despues: /'
    ;;
  "")
    df -h / | tail -1 | sed 's/^/antes:   /'
    if [ "${FREE_DISK_DRY_RUN:-0}" = 1 ]; then printf 'borraria: %s\n' "${dirs[*]}"; exit 0; fi
    rm_all
    df -h / | tail -1 | sed 's/^/despues: /'
    ;;
  *) echo "uso: free-disk.sh [--background | --wait]" >&2; exit 2 ;;
esac
