#!/usr/bin/env bash
# db-gated-followup.sh <publish|check|complete|hash> · D-05 optimización (T-05 × TREE_SKIP), solo api. NO es canónico (no está en el manifiesto de vendor.sh):
# ci-tree-status.sh (canónico) sigue publicando `tested-tree` = `partial:<árbol>` y `tested` nunca lo da por probado; este script añade, APARTE, un marcador propio.
#
#   Marcador  contexto `tested-tree-partial`, descripción `<árbol>:<sha256 de la lista de specs filtradas>` (la salida de `db_gated_specs.rb list`).
#             Significa: «todo el árbol salvo EXACTAMENTE esas specs pasó en el PR». El hash de la lista es parte de la clave: si el filtro cambia entre el PR y el push, no coincide.
#   publish   (ci-gate, PR)   REPO HEAD_SHA MERGE_SHA DB_GATED_STATES [DB_GATED_EXPECT=6]: publica el marcador SOLO si hay EXACTAMENTE EXPECT tokens, todos `kept` o `dropped`
#             y al menos un `dropped` (con todo `kept` el publish canónico ya da un tested-tree completo; con un `unknown`/vacío/token raro no se sabe qué corrió => nada).
#   check     (plan del push)  REPO SHA: imprime `gated_only=true` + `gated_head=<sha>` si algún PR del commit tiene, como ÚLTIMO estado del contexto, un success con la clave
#             exacta del árbol de SHA y la lista vigente; en cualquier otro caso (404, null, árbol/lista distintos, estado no verde, PR ajeno, ruby caído) `gated_only=false`. Siempre rc 0.
#   complete  (tras el job gated verde) REPO SHA GATED_HEAD: re-verifica el marcador en GATED_HEAD (debe ser cabeza de un PR del commit) y publica `tested-tree` = árbol completo. rc != 0 si no.
#   hash      imprime el hash de la lista (pruebas).
# Fail-cerrado: «gated_only=false» = la suite completa, como antes de esta optimización.
set -uo pipefail
SD=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
MARKER=tested-tree-partial

list_hash() {
  local list h
  list=$(ruby "$SD/db_gated_specs.rb" list 2>/dev/null) || return 1
  [ -n "$list" ] || return 1
  h=$({ printf '%s\n' "$list" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; }; } | cut -d' ' -f1)
  case "$h" in *[!0-9a-f]* | '') return 1 ;; esac
  [ "${#h}" = 64 ] || return 1
  printf '%s\n' "$h"
}

tree_of() { # sha -> árbol (rc 1 si no se puede leer)
  local t
  t=$(gh api "repos/$REPO/git/commits/$1" --jq '.tree.sha // empty' 2>/dev/null) || return 1
  [ -n "$t" ] && [ "$t" != null ] || return 1
  printf '%s\n' "$t"
}

# ¿Es el ÚLTIMO estado del marcador en la cabeza $1 (de CUALQUIER autor: uno posterior ajeno lo anula, fail-cerrado) un success publicado por el bot de Actions (NB-5: ci-gate y
# `complete` publican con GITHUB_TOKEN => creator `github-actions[bot]`) con la descripción $2?
marker_ok() {
  local d
  d=$(gh api "repos/$REPO/commits/$1/statuses?per_page=100" \
    --jq "[.[] | select(.context == \"$MARKER\")] | first | select(.state == \"success\" and .creator.login == \"github-actions[bot]\") | .description // empty" 2>/dev/null) || return 1
  [ "$d" = "$2" ]
}

# imprime la cabeza del PR que lleva el marcador vigente de $SHA (rc 1 si ninguna)
find_head() {
  local tree hash key heads h
  [ -n "${REPO:-}" ] && [ -n "${SHA:-}" ] || return 1
  tree=$(tree_of "$SHA") || return 1
  hash=$(list_hash) || return 1
  key="$tree:$hash"
  heads=$(gh api "repos/$REPO/commits/$SHA/pulls" --jq '.[].head.sha' 2>/dev/null) || return 1
  for h in $heads; do
    if marker_ok "$h" "$key"; then printf '%s\n' "$h"; return 0; fi
  done
  return 1
}

cmd_check() {
  local h
  if h=$(find_head) && [ -n "$h" ]; then
    echo "gated_only=true"
    echo "gated_head=$h"
  else
    echo "gated_only=false"
  fi
}

cmd_complete() {
  local h tree
  [ -n "${GATED_HEAD:-}" ] || { echo "complete: sin GATED_HEAD" >&2; return 1; }
  h=$(find_head) || { echo "complete: el marcador ya no coincide (árbol, lista o PR): no se publica" >&2; return 1; }
  [ "$h" = "$GATED_HEAD" ] || { echo "complete: GATED_HEAD no es la cabeza que lleva el marcador" >&2; return 1; }
  tree=$(tree_of "$SHA") || return 1
  gh api -X POST "repos/$REPO/statuses/$GATED_HEAD" -f state=success -f context=tested-tree -f "description=$tree" >/dev/null
}

cmd_publish() {
  local expect=${DB_GATED_EXPECT:-6} n=0 dropped=0 t tree hash
  [ "${DB_GATED_STATES+x}" = x ] || { echo "publish: sin DB_GATED_STATES (nada)"; return 0; }
  for t in $DB_GATED_STATES; do
    case "$t" in kept) ;; dropped) dropped=$((dropped + 1)) ;; *) echo "publish: token '$t' (no es kept/dropped): sin marcador"; return 0 ;; esac
    n=$((n + 1))
  done
  [ "$n" = "$expect" ] || { echo "publish: $n tokens de $expect: sin marcador"; return 0; }
  [ "$dropped" -gt 0 ] || { echo "publish: nada se saltó (tested-tree completo lo da el publish canónico)"; return 0; }
  tree=$(tree_of "$MERGE_SHA") || { echo "publish: no pude leer el árbol del merge" >&2; return 1; }
  hash=$(list_hash) || { echo "publish: no pude calcular la lista filtrada" >&2; return 1; }
  gh api -X POST "repos/$REPO/statuses/$HEAD_SHA" -f state=success -f "context=$MARKER" -f "description=$tree:$hash" >/dev/null
}

case "${1:-}" in
  check) cmd_check ;;
  complete) cmd_complete ;;
  publish) cmd_publish ;;
  hash) list_hash ;;
  *) echo "uso: $0 publish|check|complete|hash" >&2; exit 2 ;;
esac
