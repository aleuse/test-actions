#!/usr/bin/env bash
# ci-tree-status.sh <verdict|head-state|publish|tested> · veredicto de `ci-gate` y estado `tested-tree`. Idéntico en api/os/front.
#  verdict   PLAN_RESULT PLAN_RUN PLAN_REASON NEEDS_RESULTS HEAD_STATE [CI_PROFILE CI_GATING CI_GATING_DRAFT_RED] -> state=success|failure, message=
#            Interruptores vía ci-profile.sh (flujo nuevo por defecto: gating y draft_red ENCENDIDOS; `CI_PROFILE=legacy` o `CI_GATING=off` = como la base). Valor inválido => rc 1.
#            CI_GATING_DRAFT_RED: con gating encendido el borrador sale ROJO POR DEFECTO (solo `off` lo vuelve verde; insensible a mayúsculas, `off ` = error).
#            Es el fail-safe real si ci-trigger no corre o falla al pasar a listo (`gh pr ready --undo` NO funciona con GITHUB_TOKEN, hallazgo H2 del sandbox).
#            Con el gating apagado el veredicto no cambia (verde, idéntico a la base).
#            Invariante «run=false solo puede dar verde si…» (ci-golden.test.sh): verde solo con reason docs-only, tested-tree, noop-off (no aplica), borrador con draft_red/gating apagados
#            (excepción explícita) o HEAD_STATE=passed (el head ya pasó el CI real). Todo lo demás es rojo.
#  head-state REPO HEAD_SHA CI_CHECKS(coma) CI_ANCHOR(coma, todos deben estar en success) -> passed|failed|pending|none (último check NO omitido de cada nombre; omitido = no cuenta)
#            CI_CHECKS/CI_ANCHOR deben ser los jobs reales (p. ej. los shards), NUNCA el agregador `Test`: un run no-op lo deja en success.
#  publish   REPO HEAD_SHA MERGE_SHA [DB_GATED_STATES DB_GATED_EXPECT] -> estado `tested-tree` en el head con el tree del merge probado (sin checkout).
#            T-05 × TREE_SKIP (api): si el run de PR pudo saltar las 2 specs lentas (DB_GATED_STATES definida y no todos sus tokens son `kept`, o menos de DB_GATED_EXPECT=6 tokens),
#            el árbol NO se probó completo: la descripción es `partial:<tree>` y `tested` NO lo da por probado (el push a la base corre la suite completa). Sin DB_GATED_STATES (front/os) = completo.
#  tested    REPO SHA -> true si algún PR de SHA tiene `tested-tree` == tree de SHA (un `partial:<tree>` nunca coincide: D-05 no omite la suite del push)
set -euo pipefail
# Interruptores: ci-profile.sh (misma carpeta); rc 2 de pc_on (configuración inválida) => el script sale con 1 (rojo visible).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ci-profile.sh"
flag() { local rc=0; pc_on "$1" || rc=$?; case $rc in 0) return 0 ;; 1) return 1 ;; *) exit 1 ;; esac; }

verdict() {
  local run=${PLAN_RUN:-} reason=${PLAN_REASON:-} hs=${HEAD_STATE:-none} res=${NEEDS_RESULTS:-}
  red() { echo "state=failure"; echo "message=$1"; }
  grn() { echo "state=success"; echo "message=$1"; }
  [ "${PLAN_RESULT:-}" = success ] || { red "plan no terminó bien (${PLAN_RESULT:-sin resultado})"; return; }
  case "$run" in
    true) case " $res " in *" failure "* | *" cancelled "*) red "falló un job del CI" ;; *) grn "CI en verde" ;; esac ;;
    false)
      case "$reason" in
        draft) if flag draft_red && flag gating; then red "borrador: el CI corre al marcarlo listo (ci-trigger) o con ci:run; hasta entonces no es fusionable"
               else grn "borrador: el CI no corre por diseño"; fi; return ;;
        docs-only) grn "solo documentación segura: el CI no corre por diseño"; return ;;
        tested-tree) grn "árbol ya probado en el PR"; return ;;
        noop-off | no-label | other-label) ;;
        *) red "motivo desconocido '$reason'"; return ;;
      esac
      case "$hs" in
        failed) red "el head tiene checks de CI en rojo" ;;
        passed) grn "el head ya pasó el CI" ;;
        *) if [ "$reason" = noop-off ] || ! flag gating; then grn "gating apagado"
           else red "PR listo sin corrida de CI en este head: añade la etiqueta ci:run"; fi ;;
      esac ;;
    *) red "plan sin decisión (run='$run')" ;;
  esac
}

head_state() {
  gh api --paginate "repos/$REPO/commits/$HEAD_SHA/check-runs?per_page=100" --jq '.check_runs[]' |
    jq -rs --arg names "${CI_CHECKS:-}" --arg anchor "${CI_ANCHOR:?CI_ANCHOR (checks reales, coma)}" '
      ($names | split(",")) as $n
      | [.[] | select(.name as $x | $n | index($x)) | select(.conclusion != "skipped")]
      | group_by(.name) | map(sort_by(.started_at) | last) as $l
      | if any($l[]; .conclusion == null) then "pending"
        elif any($l[]; .conclusion | IN("failure","cancelled","timed_out","action_required","startup_failure")) then "failed"
        elif ($anchor | split(",")) as $a | all($a[]; . as $x | any($l[]; .name == $x and .conclusion == "success")) then "passed"
        else "none" end'
}

# ¿Pudo el run saltar specs? Solo si el workflow declara DB_GATED_STATES (api, T-05): una lista de estados por shard; completo = EXACTAMENTE DB_GATED_EXPECT (6) tokens `kept`.
# Cualquier otra cosa (`dropped`, vacío por un output que no llegó, menos tokens) => parcial (fail-cerrado hacia «correr más»).
db_gated_partial() {
  [ "${DB_GATED_STATES+x}" = x ] || return 1
  local t n=0
  for t in $DB_GATED_STATES; do [ "$t" = kept ] || return 0; n=$((n + 1)); done
  [ "$n" = "${DB_GATED_EXPECT:-6}" ] || return 0
  return 1
}

publish() {
  local tree desc; tree=$(gh api "repos/$REPO/git/commits/$MERGE_SHA" --jq .tree.sha)
  desc=$tree; if db_gated_partial; then desc="partial:$tree"; fi
  gh api -X POST "repos/$REPO/statuses/$HEAD_SHA" -f state=success -f context=tested-tree -f "description=$desc" >/dev/null
}

tested() {
  local tree head desc; tree=$(gh api "repos/$REPO/git/commits/$SHA" --jq .tree.sha)
  for head in $(gh api "repos/$REPO/commits/$SHA/pulls" --jq '.[].head.sha'); do
    desc=$(gh api "repos/$REPO/commits/$head/statuses?per_page=100" \
      --jq '[.[] | select(.context == "tested-tree" and .state == "success") | .description] | first // ""')
    if [ "$desc" = "$tree" ]; then echo true; return; fi
  done
  echo false
}

case "${1:-}" in
  verdict) verdict ;; head-state) head_state ;; publish) publish ;; tested) tested ;;
  *) echo "uso: $0 verdict|head-state|publish|tested" >&2; exit 2 ;;
esac
