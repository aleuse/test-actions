#!/usr/bin/env bash
# ci-trigger.sh <decide|live|run> · lógica de ci-trigger.yml (D-01, diseño B2). Idéntico en api/os/front (se edita en devx/tools/ci/ y se copia).
# Por qué re-run y no workflow_dispatch: los checks de un run `workflow_dispatch` NO satisfacen un check requerido (doc de GitHub,
# «Troubleshooting required status checks»: solo cuentan push, pull_request, pull_request_review, pull_request_target, deployment,
# deployment_status). `gh run rerun` re-ejecuta el MISMO run `pull_request` del head (misma suite, mismo sha, evento pull_request) y sus
# checks reemplazan a los del intento anterior. Un re-run conserva el payload viejo: ci-plan.sh lee el estado vivo (subcomando `live`).
#  decide  ACTION LABEL DRAFT SAME_REPO PR_USER HEAD_REF CI_GATING CI_GATING_HUMANS -> act=rerun|skip reason= add_label=true|false (pura)
#  live    REPO PR -> draft=… labels=[…] a $GITHUB_OUTPUT (sin dato => sin salida y aviso: el plan cae al payload, fail-safe)
#  run     decide + (ready_for_review: pone ci:run) + espera a que el run del head termine + si ci:run sigue puesta, re-run (3 intentos)
#          REPO PR HEAD_SHA GH_TOKEN [WAIT_S=600 POLL_S=15 TRIES=3 BACKOFF_S=5 CI_WORKFLOW_PATH=.github/workflows/ci.yml]
# La etiqueta la CONSUME el job agregador del run (ci-gate/ci-summary, paso «Consume the ci:run label»), no este script.
set -euo pipefail
GATE_LABEL=ci:run

decide() {
  o() { printf 'act=%s\nreason=%s\nadd_label=%s\n' "$1" "$2" "$3"; }
  [ "${CI_GATING:-}" = on ] || { o skip gating-off false; return 0; }
  [ "${SAME_REPO:-}" = true ] || { o skip fork false; return 0; }
  [ "${PR_USER:-}" != 'dependabot[bot]' ] || { o skip dependabot false; return 0; }
  case "${HEAD_REF:-}" in agent/*) ;; *) [ "${CI_GATING_HUMANS:-}" = on ] || { o skip not-gated false; return 0; } ;; esac
  [ "${DRAFT:-}" != true ] || { o skip draft false; return 0; }
  case "${ACTION:-}" in
    ready_for_review) o rerun ready true ;;
    labeled) if [ "${LABEL:-}" = "$GATE_LABEL" ]; then o rerun label false; else o skip other-label false; fi ;;
    *) o skip other-event false ;;
  esac
}

live() {
  local j out=${GITHUB_OUTPUT:-/dev/stdout}
  if ! j=$(gh api "repos/${REPO:?}/pulls/${PR:?}" 2>/dev/null) || ! jq -e '.labels' >/dev/null 2>&1 <<<"$j"; then
    echo "::warning::estado vivo del PR no disponible: el plan usa el payload del run" >&2; return 0
  fi
  printf 'draft=%s\nlabels=%s\n' "$(jq -r '.draft' <<<"$j")" "$(jq -c '[.labels[].name]' <<<"$j")" >>"$out"
}

has_label() { local l; l=$(gh api --paginate "repos/$REPO/issues/$PR/labels" --jq '.[].name') || return 1; grep -qx "$GATE_LABEL" <<<"$l"; }

latest_run() { # "<id> <status>" del run más reciente de ci.yml con evento pull_request en este head (vacío si no hay)
  gh api "repos/$REPO/actions/runs?head_sha=$HEAD_SHA&event=pull_request&per_page=50" |
    jq -r --arg p "${CI_WORKFLOW_PATH:-.github/workflows/ci.yml}" \
      '[.workflow_runs[] | select(.path | startswith($p))] | sort_by(.created_at) | last | select(. != null) | "\(.id) \(.status)"'
}

run() {
  : "${REPO:?}" "${PR:?}" "${HEAD_SHA:?}"
  local d act reason add id st now deadline i
  d=$(decide); act=$(sed -n 's/^act=//p' <<<"$d"); reason=$(sed -n 's/^reason=//p' <<<"$d"); add=$(sed -n 's/^add_label=//p' <<<"$d")
  if [ "$act" != rerun ]; then echo "ci-trigger: nada que hacer ($reason)"; return 0; fi
  if [ "$add" = true ]; then
    gh api -X POST "repos/$REPO/issues/$PR/labels" -f "labels[]=$GATE_LABEL" >/dev/null || { echo "::error::no pude poner $GATE_LABEL"; return 1; }
  fi
  deadline=$(( $(date +%s) + ${WAIT_S:-600} ))
  while :; do
    read -r id st < <(latest_run || true) || true
    if [ -n "${id:-}" ] && [ "${st:-}" = completed ]; then break; fi
    now=$(date +%s)
    if [ "$now" -ge "$deadline" ]; then
      echo "::error::sin run de ci.yml terminado para $HEAD_SHA tras ${WAIT_S:-600}s (id='${id:-}' estado='${st:-}'): no se re-ejecuta; la etiqueta $GATE_LABEL sigue puesta"; return 1
    fi
    sleep "${POLL_S:-15}"; id=""; st=""
  done
  if ! has_label; then echo "ci-trigger: $GATE_LABEL ya consumida por el run del head: nada que re-ejecutar"; return 0; fi
  for i in $(seq 1 "${TRIES:-3}"); do
    if gh api -X POST "repos/$REPO/actions/runs/$id/rerun" >/dev/null; then echo "ci-trigger: re-run pedido del run $id (head $HEAD_SHA, intento $i)"; return 0; fi
    sleep "${BACKOFF_S:-5}"
  done
  echo "::error::el re-run del run $id falló tras ${TRIES:-3} intentos"; return 1
}

case "${1:-}" in
  decide) decide ;; live) live ;; run) run ;;
  *) echo "uso: $0 decide|live|run" >&2; exit 2 ;;
esac
