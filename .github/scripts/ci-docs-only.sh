#!/usr/bin/env bash
# ci-docs-only.sh · stdin: rutas del diff COMPLETO del PR (una por linea; incluye el nombre anterior de los renombrados). Salida: docs_only=true|false.
# true solo si hay al menos una ruta y TODAS casan con .github/ci-docs-only-paths.txt (PATHS_FILE). Cualquier duda => false (el CI corre).
set -uo pipefail
PF=${PATHS_FILE:-.github/ci-docs-only-paths.txt}
res() { echo "docs_only=$1"; exit 0; }
[ -r "$PF" ] || res false
pats=(); while IFS= read -r l; do case "$l" in '' | '#'*) ;; *) pats+=("$l") ;; esac; done < "$PF"
[ ${#pats[@]} -gt 0 ] || res false
n=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "/$f/" in */../* | */./* | //*) res false ;; esac
  ok=false
  for p in "${pats[@]}"; do
    # shellcheck disable=SC2254
    case "$f" in $p) ok=true; break ;; esac
  done
  $ok || res false
  n=$((n+1))
done
if [ "$n" -gt 0 ]; then res true; fi
res false
