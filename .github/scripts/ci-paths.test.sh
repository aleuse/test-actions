#!/usr/bin/env bash
# Pruebas de ci-paths.sh (D-08, solo-docs). Uso: bash .github/scripts/ci-paths.test.sh
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
P=0; F=0
t() { local want=$1; shift; local got; got=$(printf '%s\n' "$@" | bash .github/scripts/ci-paths.sh)
  if [ "$got" = "code=$want" ]; then P=$((P+1)); else F=$((F+1)); echo "FAIL [$*] esperaba code=$want y dio $got"; fi; }
# solo docs: sin CI
t false README.md
t false docs/guia.md
t false docs/sub/otra-guia.md README.md
t false docs/diagrama.png docs/x.md
t false CHANGELOG.md
# código o mezcla: CI completo
t true src/main.rs
t true crates/aios-core/src/lib.rs docs/x.md
t true .github/workflows/ci.yml
t true ci/pins.env
t true Cargo.lock
t true migrations/0178_x.sql
# docs que un test lee: CI completo (hueco del filtro de fase 1: check-runbook.sh y check-task-defs.sh leen estos archivos)
t true docs/ci.md
t true docs/runbook-operacion.md
t true docs/runbook/operador-kill-y-reversion.md
t true docs/ops/k7-prorroga-candidato-b7.md
t true README.md docs/ci.md
# .md de fixtures/contratos y docs que no son documentos: CI completo
t true crates/aios-core/tests/fixtures/s05-tracer/instructions/root.md
t true tests/fixtures/cd4/cd4-hostil.md
t true contracts/bus/README.md
t true verification/corpus-w/sintetico-01.md
t true ecs/README.md
t true docs/verification/20261029/m49/m49_recovery_shared_helpers.rs
t true docs/e/pendientes/m1-e1-source-layout-partition.patch
t true docs/verification/20261029/m49/m49_negative_rollback_only.psql
t true docs/sin-extension
# falla seguro
t true            # lista vacía
t true "../fuera.md"
t true "docs/../src/x.rs"
# un renombrado de código a docs aparece como dos rutas con --no-renames (el filtro del workflow lo usa)
t true src/a.rs docs/a.md
# el consumo del archivo de docs real: todo CONSUMIDOS existe en el repo (si se renombra, esta prueba avisa y hay que actualizar la lista)
for f in $(sed -n '/^CONSUMIDOS=(/,/^)/p' .github/scripts/ci-paths.sh | grep -E '^  docs/' ); do
  if [ -f "$f" ]; then P=$((P+1)); else F=$((F+1)); echo "FAIL CONSUMIDOS apunta a un archivo que no existe: $f"; fi
done
echo "-- $P ok, $F fallos"; [ "$F" -eq 0 ]
