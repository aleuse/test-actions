#!/usr/bin/env bash
# ci-paths.sh · D-08 (solo-docs). Lee la lista de archivos cambiados (uno por línea, stdin) e imprime `code=true|false`.
# `code=false` SOLO si TODOS los archivos son documentación pura que ningún test ni script lee. Lista vacía => code=true (falla seguro).
# Se usa por condición de job (`needs.changes.outputs.code`), NUNCA con `paths-ignore` (dejaría el check requerido pendiente).
#
# Documentación pura = (a) `*.md|*.txt|imágenes` en la raíz, o (b) `docs/**` con extensión de documento, y NO está en CONSUMIDOS.
# Antes (fase 1) bastaba `docs/*` o `*.md` en cualquier ruta; eso dejaba sin CI tres clases de cambio que sí alteran el veredicto:
#   1. docs que un test lee: docs/ci.md y docs/runbook-operacion.md (shape-checks de `test`: check-runbook.sh, ecs/tests/check-task-defs.sh),
#      docs/runbook/operador-kill-y-reversion.md (scripts/ops/tests), docs/ops/k7-prorroga-candidato-b7.md (test-k7-candidato-ro.sh);
#   2. `.md` de fixtures/contratos bajo crates/, tests/, verification/, contracts/... (p. ej. cd4-hostil.md entra con include_bytes!);
#   3. `docs/**/*.rs|.psql|.patch` (no son documentos).
# Más estricto = más corridas de CI, nunca un falso verde. Cada ruta nueva leída por un test se añade a CONSUMIDOS (prueba: ci-paths.test.sh).
set -euo pipefail

CONSUMIDOS=(
  docs/ci.md
  docs/runbook-operacion.md
  docs/runbook/operador-kill-y-reversion.md
  docs/ops/k7-prorroga-candidato-b7.md
)

is_doc() {
  local f=$1 c
  for c in "${CONSUMIDOS[@]}"; do [ "$f" = "$c" ] && return 1; done
  case "$f" in
    */../* | ../* | *\\*) return 1 ;; # rutas raras: no se confía
    docs/*.md | docs/*.txt | docs/*.png | docs/*.jpg | docs/*.jpeg | docs/*.svg | docs/*.gif | docs/*.pdf) return 0 ;;
    docs/*) return 1 ;;                # docs/**/*.rs, .psql, .patch, sin extensión...: código
    */*) return 1 ;;                   # .md bajo cualquier otro directorio (crates/, tests/, contracts/, ...): puede ser fixture o contrato
    *.md | *.txt) return 0 ;;          # raíz: README.md, CHANGELOG.md...
    *) return 1 ;;
  esac
}

n=0; code=false
while IFS= read -r f || [ -n "$f" ]; do
  [ -z "$f" ] && continue
  n=$((n + 1))
  is_doc "$f" || code=true
done
[ "$n" -gt 0 ] || code=true
echo "code=$code"
