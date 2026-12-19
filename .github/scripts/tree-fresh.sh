#!/usr/bin/env bash
# tree-fresh.sh <decide|publish|sweep> · D-06 plan B (sin cola de merge): «rama al dia SOLO cuando el arbol difiere».
# Idea: D-05 omite la suite en el push a la base si el arbol del merge ya se probo en el PR (estado `tested-tree`, ver ci-tree-status.sh). Si la base
# se movio y el arbol del merge de HOY difiere del probado, hay que probarlo de nuevo: en vez de exigir «rama al dia» siempre (strict, que obliga a
# actualizar TODA rama tras cada merge), el estado `tree-fresh` se pone en ROJO solo en ese caso y pide actualizar la rama (un push, un CI) antes de fusionar.
#  decide   HEAD_REF MERGEABLE(true|false|null) TESTED_TREE CURRENT_TREE [DRAFT]  -> state=success|failure|pending, message=, action=none|update-branch|resolve-conflict|wait|run-ci
#  publish  REPO PR                       -> lee el PR (mergeable, merge_commit_sha, head) y el `tested-tree` del head, y publica el estado `tree-fresh` en el head
#  sweep    REPO BASE                     -> publish de todos los PR abiertos contra BASE (se llama en cada push a la base: la base se movio)
# El estado se publica por la API de statuses (contexto `tree-fresh`); un ruleset puede exigir ese contexto (ver grouped/tree-fresh JSON, DESACTIVADO).
# Ramas que no son agent/* y borradores: success «no aplica» (el estado debe existir siempre para no dejar el contexto requerido en «Expected»).
# LIMITES CONOCIDOS (D-06, triados en la correccion): (1) el arbol del merge difiere siempre que la base cambie CUALQUIER archivo, asi que tras casi cada merge
#   a la base el estado pasa a rojo: el ahorro frente a «rama al dia» estricto hay que medirlo en el sandbox antes de darlo por bueno (no es un falso verde).
#   (2) `pending` (mergeable sigue null tras TREE_FRESH_TRIES x TREE_FRESH_SLEEP) bloquea y se reevalua solo en el siguiente evento (push al PR, push a la base o
#   workflow_dispatch): no hay reintento propio; es falla cerrada, no falso verde. Activacion: vigilar PR atascados en pending en el sandbox.
# Idéntico en api/os/front: se edita en devx/tools/ci/ y se copia (prueba de hash).
set -euo pipefail
# el prefijo agent/ se compara sin distinguir mayusculas (como startsWith() de Actions); asi `Agent/x` no evade el estado
is_agent() { case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in agent/*) return 0 ;; *) return 1 ;; esac; }

decide() {
  local out=${GITHUB_OUTPUT:-/dev/stdout}
  o() { printf 'state=%s\nmessage=%s\naction=%s\n' "$1" "$2" "$3" >>"$out"; }
  is_agent "${HEAD_REF:-}" || { o success "no aplica: la rama no es agent/*" none; return; }
  TESTED_TREE=$(printf '%s' "${TESTED_TREE:-}" | tr -d '[:space:]'); CURRENT_TREE=$(printf '%s' "${CURRENT_TREE:-}" | tr -d '[:space:]')
  [ "${DRAFT:-}" != true ] || { o success "borrador: no aplica" none; return; }
  case "${MERGEABLE:-}" in
    false) o failure "conflicto con la base: resuelve el conflicto (un push) y se vuelve a calcular" resolve-conflict; return ;;
    true) ;;
    *) o pending "GitHub aun calcula si el PR se puede fusionar" wait; return ;;
  esac
  if [ -z "${TESTED_TREE:-}" ]; then o success "sin tested-tree: no hay arbol que comparar; el CI del head (ci-gate) decide" run-ci; return; fi
  if [ -z "${CURRENT_TREE:-}" ]; then o pending "sin merge_commit_sha todavia" wait; return; fi
  if [ "$TESTED_TREE" = "$CURRENT_TREE" ]; then o success "arbol del merge = arbol probado: no hace falta actualizar la rama" none
  else o failure "la base cambio y el arbol del merge difiere del probado: actualiza la rama (merge de la base) para probar el arbol real" update-branch; fi
}

# PR -> variables de decide (lee de la API; sin checkout)
pr_inputs() { # REPO PR
  local j; j=$(gh api "repos/$1/pulls/$2" --jq '{head_ref:.head.ref, head_sha:.head.sha, draft, mergeable, merge: .merge_commit_sha}')
  HEAD_REF=$(jq -r .head_ref <<<"$j"); HEAD_SHA=$(jq -r .head_sha <<<"$j"); DRAFT=$(jq -r .draft <<<"$j"); MERGEABLE=$(jq -r '.mergeable // "null"' <<<"$j"); MERGE_SHA=$(jq -r '.merge // ""' <<<"$j")
}
publish() { # REPO PR
  local repo=$1 pr=$2 tries=${TREE_FRESH_TRIES:-5} d i
  for i in $(seq 1 "$tries"); do pr_inputs "$repo" "$pr"; [ "$MERGEABLE" != null ] && break; [ "$i" -lt "$tries" ] && sleep "${TREE_FRESH_SLEEP:-6}"; done
  TESTED_TREE=""; CURRENT_TREE=""
  if is_agent "$HEAD_REF" && [ "$DRAFT" != true ]; then   # humanos y borradores: decide dice «no aplica»; ahorra las llamadas
    TESTED_TREE=$(gh api "repos/$repo/commits/$HEAD_SHA/statuses?per_page=100" --jq '[.[] | select(.context == "tested-tree" and .state == "success") | .description] | first // ""')
    [ -z "$MERGE_SHA" ] || CURRENT_TREE=$(gh api "repos/$repo/git/commits/$MERGE_SHA" --jq .tree.sha)
  fi
  export HEAD_REF DRAFT MERGEABLE TESTED_TREE CURRENT_TREE
  d=$(GITHUB_OUTPUT=/dev/stdout decide); local st msg act
  st=$(sed -n 's/^state=//p' <<<"$d"); msg=$(sed -n 's/^message=//p' <<<"$d"); act=$(sed -n 's/^action=//p' <<<"$d")
  gh api -X POST "repos/$repo/statuses/$HEAD_SHA" -f state="$st" -f context=tree-fresh -f "description=${msg:0:140}" >/dev/null
  echo "PR #$pr $HEAD_SHA tree-fresh=$st action=$act"
}
sweep() { # REPO BASE
  local repo=$1 base=$2 rows n ref sha draft
  rows=$(gh api --paginate "repos/$repo/pulls?state=open&base=$base&per_page=100" --jq '.[] | [.number, .head.ref, .head.sha, .draft] | @tsv')
  # 1) la base se movio: cualquier estado anterior ya no vale. Antes de evaluar nada (cada PR puede tardar hasta ~30 s esperando `mergeable`) todo agent/* no
  #    borrador pasa a pending: asi un sweep cortado por tiempo deja pending (bloquea, falla cerrado) y no un success viejo (falso verde de base desplazada).
  while IFS=$'\t' read -r n ref sha draft; do
    [ -n "$n" ] || continue
    if is_agent "$ref" && [ "$draft" != true ]; then
      gh api -X POST "repos/$repo/statuses/$sha" -f state=pending -f context=tree-fresh -f "description=la base cambio: recalculando el arbol del merge" >/dev/null
    fi
  done <<<"$rows"
  # 2) evaluacion real de cada PR
  while IFS=$'\t' read -r n ref sha draft; do [ -z "$n" ] || publish "$repo" "$n"; done <<<"$rows"
}

case "${1:-}" in
  decide) decide ;;
  publish) publish "${2:?REPO}" "${3:?PR}" ;;
  sweep) sweep "${2:?REPO}" "${3:?BASE}" ;;
  *) echo "uso: $0 decide|publish REPO PR|sweep REPO BASE" >&2; exit 2 ;;
esac
