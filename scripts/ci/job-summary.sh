#!/usr/bin/env bash
# Resumen por job en $GITHUB_STEP_SUMMARY: estado, pines/versiones, cache hit/miss, tiempos por paso (run-logged) y, si
# fallo, el siguiente paso. Entradas (env): JOB_NAME, JOB_STATUS, CACHE_HIT, SUMMARY_INFO (lineas clave=valor, sin secretos).
set -euo pipefail
dir=${CI_LOG_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ci-logs}
out=${GITHUB_STEP_SUMMARY:-/dev/stdout}
job=${JOB_NAME:-job} st=${JOB_STATUS:-unknown}
cache=${CACHE_HIT:-}
case "$cache" in true) c="hit";; false) c="miss";; "") c="n/a";; *) c="$cache";; esac
{
  echo "### $job: $st"
  echo
  echo "- cache de cargo: **$c**"
  if [ -n "${SUMMARY_INFO:-}" ]; then
    echo "- pines y versiones:"
    echo "$SUMMARY_INFO" | sed '/^$/d; s/^/  - `/; s/$/`/'
  fi
  if [ -f "$dir/rows.md" ]; then
    echo
    echo "| paso | resultado | tiempo |"
    echo "|---|---|---|"
    cat "$dir/rows.md"
  fi
  if [ "$st" != success ] && [ "$st" != unknown ]; then
    echo
    echo "**Siguiente paso:** abre el grupo ::group:: del paso fallido, copia el comando 'Reproducir en local' del ::error y"
    echo "ejecutalo; el log completo esta en el artefacto \`ci-logs-$job\` (3 dias). Guia: docs/ci.md."
    for f in "$dir"/*.failures.txt; do
      [ -f "$f" ] || continue
      echo; echo "Primeras lineas de fallo ($(basename "$f" .failures.txt)):"; echo '```'; head -10 "$f"; echo '```'
    done
  fi
} >> "$out"
