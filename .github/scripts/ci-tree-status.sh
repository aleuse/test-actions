#!/usr/bin/env bash
# ci-tree-status.sh <verdict|head-state|publish|tested> · veredicto de `ci-gate` y estado `tested-tree`. Idéntico en api/os/front.
#  verdict   PLAN_RESULT PLAN_RUN PLAN_REASON NEEDS_RESULTS HEAD_STATE CI_GATING [DRAFT_RED] -> state=success|failure, message=
#            DRAFT_RED (var CI_GATING_DRAFT_RED): con CI_GATING=on el borrador sale ROJO POR DEFECTO (vacío/sin definir/on = rojo; solo `off` lo vuelve verde).
#            Es el fail-safe real si ci-trigger no corre o falla al pasar a listo (`gh pr ready --undo` NO funciona con GITHUB_TOKEN, hallazgo H2 del sandbox).
#            Con CI_GATING apagado el veredicto no cambia (verde, idéntico a la base).
#  head-state REPO HEAD_SHA CI_CHECKS(coma) CI_ANCHOR(coma, todos deben estar en success) -> passed|failed|pending|none (último check NO omitido de cada nombre; omitido = no cuenta)
#            CI_CHECKS/CI_ANCHOR deben ser los jobs reales (p. ej. los shards), NUNCA el agregador `Test`: un run no-op lo deja en success.
#  publish   REPO HEAD_SHA MERGE_SHA -> estado `tested-tree` en el head con el tree del merge probado (sin checkout)
#  tested    REPO SHA -> true si algún PR de SHA tiene `tested-tree` == tree de SHA
set -euo pipefail

verdict() {
  local run=${PLAN_RUN:-} reason=${PLAN_REASON:-} hs=${HEAD_STATE:-none} res=${NEEDS_RESULTS:-}
  red() { echo "state=failure"; echo "message=$1"; }
  grn() { echo "state=success"; echo "message=$1"; }
  [ "${PLAN_RESULT:-}" = success ] || { red "plan no terminó bien (${PLAN_RESULT:-sin resultado})"; return; }
  case "$run" in
    true) case " $res " in *" failure "* | *" cancelled "*) red "falló un job del CI" ;; *) grn "CI en verde" ;; esac ;;
    false)
      case "$reason" in
        draft) if [ "${DRAFT_RED:-on}" != off ] && [ "${CI_GATING:-}" = on ]; then red "borrador: el CI corre al marcarlo listo (ci-trigger) o con ci:run; hasta entonces no es fusionable"
               else grn "borrador: el CI no corre por diseño"; fi; return ;;
        tested-tree) grn "árbol ya probado en el PR"; return ;;
        docs-only) grn "solo documentación segura: el CI no corre por diseño"; return ;;
        noop-off | no-label | other-label) ;;
        *) red "motivo desconocido '$reason'"; return ;;
      esac
      case "$hs" in
        failed) red "el head tiene checks de CI en rojo" ;;
        passed) grn "el head ya pasó el CI" ;;
        *) if [ "$reason" = noop-off ] || [ "${CI_GATING:-}" != on ]; then grn "gating apagado"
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

publish() {
  local tree; tree=$(gh api "repos/$REPO/git/commits/$MERGE_SHA" --jq .tree.sha)
  gh api -X POST "repos/$REPO/statuses/$HEAD_SHA" -f state=success -f context=tested-tree -f "description=$tree" >/dev/null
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
