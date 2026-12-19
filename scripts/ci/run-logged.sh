#!/usr/bin/env bash
# Ejecuta un comando de CI con diagnostico accionable: grupo ::group::, log sin ANSI en $CI_LOG_DIR, fila de resumen,
# y en fallo ::error con el comando para reproducir en local (+ file/line de rustc o de un panic) y el rc original.
# Uso: run-logged.sh <nombre> "<comando para reproducir en local>" -- <comando...>
# Los logs viajan como artefacto SOLO si el job falla (docs/ci.md). No imprime variables de entorno.
set -euo pipefail
[ "$#" -ge 4 ] && [ "$3" = "--" ] || { echo "uso: $0 <nombre> \"<repro>\" -- <comando...>" >&2; exit 2; }
name=$1 repro=$2
shift 3
dir=${CI_LOG_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ci-logs}
mkdir -p "$dir"
log=$dir/$name.log
start=$(date +%s)
echo "::group::$name   (reproducir: $repro)"
set +e
"$@" 2>&1 | sed -u $'s/\x1b\\[[0-9;]*[A-Za-z]//g' | tee "$log"
rc=${PIPESTATUS[0]}
set -e
echo "::endgroup::"
secs=$(( $(date +%s) - start ))
if [ "$rc" -eq 0 ]; then
  echo "| $name | ok | ${secs}s |" >> "$dir/rows.md"
  exit 0
fi
echo "| $name | **FALLO (exit $rc)** | ${secs}s |" >> "$dir/rows.md"
grep -nE 'FAILED|panicked at|^error(\[|:)|failures:|Error:' "$log" | head -20 > "$dir/$name.failures.txt" || true
first=$(head -1 "$dir/$name.failures.txt" 2>/dev/null | cut -c1-200 || true)
# Anotaciones con file/line: `--> ruta:linea:col` (rustc) y `panicked at ruta:linea:col` (tests).
{ grep -oE -- '--> [^ :]+:[0-9]+' "$log" | sed -E 's/^--> //' ; grep -oE 'panicked at [^ :]+:[0-9]+' "$log" | sed -E 's/^panicked at //'; } 2>/dev/null | head -5 | while IFS=: read -r f l; do
  echo "::error file=$f,line=$l,title=$name::primer punto de fallo detectado en $name; detalle en el grupo '$name' del log"
done || true
echo "::error title=$name fallo (exit $rc)::${first:-sin detalle; ver el log} | Reproducir en local: $repro | Log completo: artefacto ci-logs-* de este job (3 dias) | Guia: docs/ci.md, 'Como leer un fallo'"
exit "$rc"
