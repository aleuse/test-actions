#!/usr/bin/env bash
# ci-trigger.sh <decide|live|run> · lógica de ci-trigger.yml (D-01, diseño B2). Idéntico en api/os/front (se edita en devx/tools/ci/ y se copia).
# Por qué re-run y no workflow_dispatch: los checks de un run `workflow_dispatch` NO satisfacen un check requerido (doc de GitHub,
# «Troubleshooting required status checks»: solo cuentan push, pull_request, pull_request_review, pull_request_target, deployment,
# deployment_status). `gh run rerun` re-ejecuta el MISMO run `pull_request` del head (misma suite, mismo sha, evento pull_request) y sus
# checks reemplazan a los del intento anterior. Un re-run conserva el payload viejo: ci-plan.sh lee el estado vivo (subcomando `live`).
#  decide  ACTION LABEL DRAFT SAME_REPO PR_USER HEAD_REF CI_PROFILE CI_GATING (CI_GATING_HUMANS obsoleta, sin efecto; el flujo nuevo trae el gating ENCENDIDO por defecto, ver ci-profile.sh) -> act=rerun|skip reason= add_label=true|false (pura)
#  live    REPO PR -> draft=… labels=[…] a $GITHUB_OUTPUT. Si el GET vivo falla tras TRIES intentos => FALLA RUIDOSAMENTE (rc 1, ::error::): el job `plan`
#          queda en rojo y ci-gate también (B1: antes salía en silencio y el plan caía al payload viejo => verde sin CI)
#  run     decide + (ready_for_review: pone ci:run) + espera a que el run del head termine + si ci:run sigue puesta, re-run (3 intentos)
#          REPO PR HEAD_SHA GH_TOKEN [WAIT_S=1800 POLL_S=15 TRIES=3 BACKOFF_S=5 CI_WORKFLOW_PATH=.github/workflows/ci.yml]
#          N1 aborta (rc 0, aviso) si el head vivo del PR ya no es HEAD_SHA (el push nuevo tiene su propio run).
#          N2 si el POST de re-run es rechazado pero el run ya está en curso / con intento nuevo (otro disparo casi simultáneo), lo da por hecho (rc 0).
#          N3 si el run del head sigue en curso tras WAIT_S (30 min): aviso y rc 0 (no falla; el PR queda ROJO hasta repetir `ci:run`); sin run => rc 1.
#          Fail-safe real: el borrador sale rojo por defecto (ci-tree-status.sh); NO se puede volver a borrador con GITHUB_TOKEN (`--undo` refutado).
# La etiqueta la CONSUME el job agregador del run (ci-gate/ci-summary, paso «Consume the ci:run label»), no este script.
set -euo pipefail
# Interruptores: ci-profile.sh (misma carpeta); configuración inválida => rc 1 (rojo visible).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ci-profile.sh"
flag() { local rc=0; pc_on "$1" || rc=$?; case $rc in 0) return 0 ;; 1) return 1 ;; *) exit 1 ;; esac; }
GATE_LABEL=ci:run

decide() {
  o() { printf 'act=%s\nreason=%s\nadd_label=%s\n' "$1" "$2" "$3"; }
  flag gating || { o skip gating-off false; return 0; }
  [ "${SAME_REPO:-}" = true ] || { o skip fork false; return 0; }
  [ "${PR_USER:-}" != 'dependabot[bot]' ] || { o skip dependabot false; return 0; }
  # D-02 universal: gated toda rama salvo las de integracion main / develop / develop-… / develop/… (NB-2: ya no `develop*`; SAME_REPO ya es true aqui: un fork nunca llega a esta linea).
  # NB-1: esta es la UNICA decision de «integracion» (ci-trigger.yml ya no lleva `!= 'main'`/`startsWith(…,'develop')` en el `if:`: el YAML no distingue mayusculas y el plan si).
  case "${HEAD_REF:-}" in main | develop | develop-* | develop/*) o skip not-gated false; return 0 ;; esac
  [ "${DRAFT:-}" != true ] || { o skip draft false; return 0; }
  case "${ACTION:-}" in
    ready_for_review) o rerun ready true ;;
    labeled) if [ "${LABEL:-}" = "$GATE_LABEL" ]; then o rerun label false; else o skip other-label false; fi ;;
    *) o skip other-event false ;;
  esac
}

live() {
  local j out=${GITHUB_OUTPUT:-/dev/stdout} i
  for i in $(seq 1 "${TRIES:-3}"); do
    if j=$(gh api "repos/${REPO:?}/pulls/${PR:?}" 2>/dev/null) && jq -e '.labels and (.draft | type == "boolean")' >/dev/null 2>&1 <<<"$j"; then
      printf 'draft=%s\nlabels=%s\n' "$(jq -r '.draft' <<<"$j")" "$(jq -c '[.labels[].name]' <<<"$j")" >>"$out"; return 0
    fi
    sleep "${BACKOFF_S:-5}"
  done
  echo "::error::estado vivo del PR no disponible tras ${TRIES:-3} intentos: el CI no puede decidir con el payload viejo (fail-closed, ci-gate queda rojo)" >&2; return 1
}

live_head() { gh api "repos/${REPO:?}/pulls/${PR:?}" --jq .head.sha; }

has_label() { local l; l=$(gh api --paginate "repos/$REPO/issues/$PR/labels" --jq '.[].name') || return 1; grep -qx "$GATE_LABEL" <<<"$l"; }

latest_run() { # "<id> <status> <run_attempt>" del run más reciente de ci.yml con evento pull_request en este head y de ESTE PR (D0394: un head compartido por dos PR no mezcla runs; los de fork traen pull_requests vacío y cuentan) (vacío si no hay)
  gh api "repos/$REPO/actions/runs?head_sha=$HEAD_SHA&event=pull_request&per_page=50" |
    jq -r --arg p "${CI_WORKFLOW_PATH:-.github/workflows/ci.yml}" --argjson n "${PR:?}" \
      '[.workflow_runs[] | select(.path | startswith($p)) | select(((.pull_requests // []) | length == 0) or ((.pull_requests // []) | any(.number == $n)))] | sort_by(.created_at) | last | select(. != null) | "\(.id) \(.status) \(.run_attempt // 1)"'
}

run() {
  : "${REPO:?}" "${PR:?}" "${HEAD_SHA:?}"
  local d act reason add id st att now deadline i cur hm id2 st2 att2
  d=$(decide); act=$(sed -n 's/^act=//p' <<<"$d"); reason=$(sed -n 's/^reason=//p' <<<"$d"); add=$(sed -n 's/^add_label=//p' <<<"$d")
  if [ "$act" != rerun ]; then echo "ci-trigger: nada que hacer ($reason)"; return 0; fi
  if [ "$add" = true ]; then
    gh api -X POST "repos/$REPO/issues/$PR/labels" -f "labels[]=$GATE_LABEL" >/dev/null || { echo "::error::no pude poner $GATE_LABEL"; return 1; }
  fi
  # head_moved: rc 0 = el head cambió, 1 = igual, 2 = no se pudo leer (error ruidoso)
  head_moved() { cur=$(live_head) || { echo "::error::no pude leer el head vivo del PR"; return 2; }; [ "$cur" != "$HEAD_SHA" ]; }
  hm=0; head_moved || hm=$?
  case $hm in 0) echo "ci-trigger: el head vivo ya no es $HEAD_SHA ($cur): el push nuevo tiene su propio run; no se re-ejecuta el viejo"; return 0 ;; 2) return 1 ;; esac
  deadline=$(( $(date +%s) + ${WAIT_S:-1800} ))
  while :; do
    read -r id st att < <(latest_run || true) || true
    if [ -n "${id:-}" ] && [ "${st:-}" = completed ]; then break; fi
    now=$(date +%s)
    if [ "$now" -ge "$deadline" ]; then
      if [ -n "${id:-}" ]; then
        echo "::warning::el run $id de ci.yml sigue '${st:-}' tras ${WAIT_S:-1800}s: no se re-ejecuta (no falla el trigger). El PR queda en rojo hasta que termine ese run y se repita $GATE_LABEL"; return 0
      fi
      echo "::error::no hay run de ci.yml para $HEAD_SHA tras ${WAIT_S:-1800}s: no se re-ejecuta; la etiqueta $GATE_LABEL sigue puesta"; return 1
    fi
    sleep "${POLL_S:-15}"; id=""; st=""; att=""
  done
  if ! has_label; then echo "ci-trigger: $GATE_LABEL ya consumida por el run del head: nada que re-ejecutar"; return 0; fi
  hm=0; head_moved || hm=$?
  case $hm in 0) echo "ci-trigger: el head vivo cambió durante la espera ($cur): no se re-ejecuta el run viejo"; return 0 ;; 2) return 1 ;; esac
  for i in $(seq 1 "${TRIES:-3}"); do
    if gh api -X POST "repos/$REPO/actions/runs/$id/rerun" >/dev/null; then echo "ci-trigger: re-run pedido del run $id (head $HEAD_SHA, intento $i)"; return 0; fi
    # N2: otro disparo casi simultáneo pudo pedirlo ya (el POST se rechaza si está en curso): run en curso o run_attempt nuevo => hecho
    read -r id2 st2 att2 < <(latest_run || true) || true
    if [ "${id2:-}" = "$id" ] && { [ "${st2:-completed}" != completed ] || [ "${att2:-1}" -gt "${att:-1}" ]; }; then
      echo "ci-trigger: el re-run del run $id ya está en curso (otro disparo): nada más que hacer"; return 0
    fi
    sleep "${BACKOFF_S:-5}"
  done
  echo "::error::el re-run del run $id falló tras ${TRIES:-3} intentos"; return 1
}

case "${1:-}" in
  decide) decide ;; live) live ;; run) run ;;
  *) echo "uso: $0 decide|live|run" >&2; exit 2 ;;
esac
