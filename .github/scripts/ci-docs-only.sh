#!/usr/bin/env bash
# ci-docs-only.sh · stdin: rutas del diff COMPLETO del PR (una por linea; incluye el nombre anterior de los renombrados). Salida: docs_only=true|false.
# true solo si hay al menos una ruta y TODAS casan con .github/ci-docs-only-paths.txt (PATHS_FILE). Cualquier duda => false (el CI corre).
# Una línea `!patrón` es una EXCLUSIÓN: gana sobre cualquier patrón permitido (lecturas indirectas: un spec que lee un .md y exige que existan los paths con backticks).
set -uo pipefail
PF=${PATHS_FILE:-.github/ci-docs-only-paths.txt}
res() { echo "docs_only=$1"; exit 0; }
[ -r "$PF" ] || res false
# Línea mal formada (espacio tras `!`, espacios al borde, `!` sin patrón): el glob nunca casaría y la exclusión se perdería EN SILENCIO => error explícito (rc 2, stdout docs_only=false).
bad() { echo "docs_only=false"; echo "ci-docs-only.sh: línea mal formada en $PF: [$1] (sin CR/CRLF, sin espacios al borde ni tras '!', y '!' con patrón)" >&2; exit 2; }
pats=(); deny=(); while IFS= read -r l; do
  case "$l" in '' | '#'*) continue ;; esac
  case "$l" in *$'\r'* | ' '* | *' ' | $'\t'* | *$'\t' | '!' | '! '* | '!'$'\t'*) bad "$l" ;; esac
  case "$l" in '!'*) deny+=("${l#!}") ;; *) pats+=("$l") ;; esac; done < "$PF"
[ ${#pats[@]} -gt 0 ] || res false
n=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "/$f/" in */../* | */./* | //*) res false ;; esac
  ok=false
  for p in ${deny[@]+"${deny[@]}"}; do
    # shellcheck disable=SC2254
    case "$f" in $p) res false ;; esac
  done
  for p in "${pats[@]}"; do
    # shellcheck disable=SC2254
    case "$f" in $p) ok=true; break ;; esac
  done
  $ok || res false
  n=$((n+1))
done
if [ "$n" -gt 0 ]; then res true; fi
res false
