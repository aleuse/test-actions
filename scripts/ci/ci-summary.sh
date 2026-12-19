#!/usr/bin/env bash
# Tabula el resultado de los jobs (needs) en $GITHUB_STEP_SUMMARY y falla si alguno requerido fallo o se cancelo.
# `skipped` cuenta como superado (docs-only, PR de fork, deploy no solicitado). Entrada: NEEDS = toJSON(needs).
set -euo pipefail
: "${NEEDS:?falta NEEDS (toJSON(needs))}"
out=${GITHUB_STEP_SUMMARY:-/dev/stdout}
bad=0
{
  echo "## ci-summary"
  echo
  echo "| job | resultado |"
  echo "|---|---|"
  echo "$NEEDS" | jq -r 'to_entries[] | "| \(.key) | \(.value.result) |"'
} >> "$out"
for j in $(echo "$NEEDS" | jq -r 'to_entries[] | select(.value.result=="failure" or .value.result=="cancelled") | .key'); do
  echo "::error title=ci-summary::el job '$j' no esta en verde; abre su log (grupos ::group::) y el artefacto ci-logs-$j"
  bad=1
done
if [ "$bad" -ne 0 ]; then echo "**CI en rojo**" >> "$out"; exit 1; fi
echo "CI en verde (los jobs omitidos cuentan como superados)" >> "$out"
