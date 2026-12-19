#!/usr/bin/env bash
# Pruebas de ci-trigger.sh (decide / live / run) con un `gh` de doble; sin red. Idéntico en api/os/front.
# Uso: bash .github/scripts/ci-trigger.test.sh
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1: esperado='$2' real='$3'"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1" "$2" "$3"; }
T=$(mktemp -d "${TMPDIR:-/tmp}/ci-trigger-test.XXXXXX"); trap 'rm -rf "$T"' EXIT

# ---- decide (pura) ----
dc() { env -i PATH="$PATH" "$@" bash "$SD/ci-trigger.sh" decide | tr '\n' ' ' | sed 's/ $//'; }
d() { local n=$1 e=$2; shift 2; eq "decide: $n" "$e" "$(dc "$@")"; }
B="SAME_REPO=true PR_USER=aleuse HEAD_REF=agent/x CI_GATING=on DRAFT=false"
d "ready_for_review agente"            "act=rerun reason=ready add_label=true"   $B ACTION=ready_for_review
d "labeled ci:run agente"              "act=rerun reason=label add_label=false"  $B ACTION=labeled LABEL=ci:run
d "labeled otra etiqueta"              "act=skip reason=other-label add_label=false" $B ACTION=labeled LABEL=bug
d "labeled ci:run en borrador"         "act=skip reason=draft add_label=false"   $B ACTION=labeled LABEL=ci:run DRAFT=true
d "otro evento (synchronize)"          "act=skip reason=other-event add_label=false" $B ACTION=synchronize
d "opened no es del trigger"           "act=skip reason=other-event add_label=false" $B ACTION=opened
d "gating apagado (sin var)"           "act=skip reason=gating-off add_label=false" SAME_REPO=true PR_USER=a HEAD_REF=agent/x ACTION=labeled LABEL=ci:run
d "gating=off"                         "act=skip reason=gating-off add_label=false" $B CI_GATING=off ACTION=labeled LABEL=ci:run
d "gating=ON (mayúsculas) no cuenta"   "act=skip reason=gating-off add_label=false" $B CI_GATING=ON ACTION=labeled LABEL=ci:run
d "PR de fork"                         "act=skip reason=fork add_label=false"    $B SAME_REPO=false ACTION=labeled LABEL=ci:run
d "dependabot"                         "act=skip reason=dependabot add_label=false" $B PR_USER=dependabot[bot] HEAD_REF=dependabot/npm/x ACTION=labeled LABEL=ci:run
d "humano sin HUMANS (D-02 apagado)"   "act=skip reason=not-gated add_label=false" $B HEAD_REF=andres/x ACTION=labeled LABEL=ci:run
d "humano HUMANS=on labeled (D-02)"    "act=rerun reason=label add_label=false"  $B HEAD_REF=andres/x CI_GATING_HUMANS=on ACTION=labeled LABEL=ci:run
d "humano HUMANS=on listo (D-02)"      "act=rerun reason=ready add_label=true"   $B HEAD_REF=andres/x CI_GATING_HUMANS=on ACTION=ready_for_review
d "dependabot con HUMANS=on sigue fuera" "act=skip reason=dependabot add_label=false" $B PR_USER=dependabot[bot] HEAD_REF=dependabot/npm/x CI_GATING_HUMANS=on ACTION=labeled LABEL=ci:run
d "sin acción: nada"                   "act=skip reason=other-event add_label=false" $B

# ---- live ----
mkdir -p "$T/bin"; cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG"
case "$*" in
  "api -X POST repos/o/r/issues/7/labels"*) [ "${FAKE_LABEL_FAIL:-}" = 1 ] && exit 1; echo ci:run >> "$FAKE_LABELS"; echo '[]' ;;
  *"repos/o/r/issues/7/labels"*) cat "$FAKE_LABELS" ;;
  "api repos/o/r/pulls/7 --jq .head.sha") [ "${FAKE_HEAD_FAIL:-}" = 1 ] && exit 1
    if [ -f "${FAKE_HEADS:-/nonexistent}" ]; then # secuencia de heads: una línea por lectura (FAIL = lectura fallida); la última se repite
      n=$(cat "$FAKE_HN" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$FAKE_HN"; h=$(sed -n "${n}p" "$FAKE_HEADS"); [ -n "$h" ] || h=$(tail -1 "$FAKE_HEADS")
      [ "$h" = FAIL ] && exit 1; echo "$h"
    else echo "${FAKE_HEAD:-abc}"; fi ;;   # head vivo (N1)
  "api repos/o/r/pulls/7"*) [ "${FAKE_PULL_FAIL:-}" = 1 ] && exit 1; cat "$FAKE_PULL" ;;
  *"actions/runs?head_sha="*) # un archivo por llamada: runs.1, runs.2 ...; el último se repite
    n=$(cat "$FAKE_N" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$FAKE_N"; f="$FAKE_RUNS.$n"; [ -f "$f" ] || f=$(ls "$FAKE_RUNS".* | sort -t. -k2 -n | tail -1); cat "$f" ;;
  *"actions/runs/"*"/rerun"*) c=$(cat "$FAKE_RERUN_N" 2>/dev/null || echo 0); c=$((c+1)); echo $c > "$FAKE_RERUN_N"; [ "$c" -le "${FAKE_RERUN_FAILS:-0}" ] && exit 1; echo '{}' ;;
  *) echo "gh doble: llamada no prevista: $*" >&2; exit 9 ;;
esac
GH
chmod +x "$T/bin/gh"
export FAKE_LOG=$T/log FAKE_LABELS=$T/labels FAKE_PULL=$T/pull FAKE_RUNS=$T/runs FAKE_N=$T/n FAKE_RERUN_N=$T/rn FAKE_HEADS=$T/heads FAKE_HN=$T/hn
reset() { : > "$FAKE_LOG"; : > "$FAKE_LABELS"; rm -f "$FAKE_RUNS".* "$FAKE_N" "$FAKE_RERUN_N" "$FAKE_HEADS" "$FAKE_HN"; unset FAKE_RERUN_FAILS FAKE_LABEL_FAIL FAKE_PULL_FAIL FAKE_HEAD FAKE_HEAD_FAIL; }
lv() { env -i PATH="$T/bin:$PATH" FAKE_LOG="$FAKE_LOG" FAKE_PULL="$FAKE_PULL" ${FAKE_PULL_FAIL:+FAKE_PULL_FAIL=1} GITHUB_OUTPUT="$T/lo" REPO=o/r PR=7 bash "$SD/ci-trigger.sh" live 2>/dev/null; tr '\n' ' ' < "$T/lo" | sed 's/ $//'; : > "$T/lo"; }
reset; : > "$T/lo"
echo '{"draft":false,"labels":[{"name":"ci:run"},{"name":"bug"}]}' > "$FAKE_PULL"; eq "live: draft y etiquetas" 'draft=false labels=["ci:run","bug"]' "$(lv)"
echo '{"draft":true,"labels":[]}' > "$FAKE_PULL";                                  eq "live: borrador sin etiquetas" 'draft=true labels=[]' "$(lv)"
# B1: si el GET vivo falla o es ilegible, el subcomando FALLA (rc 1) y no emite salida: ci-plan nunca cae al payload viejo en silencio
lrc() { env -i PATH="$T/bin:$PATH" FAKE_LOG="$FAKE_LOG" FAKE_PULL="$FAKE_PULL" ${FAKE_PULL_FAIL:+FAKE_PULL_FAIL=1} GITHUB_OUTPUT="$T/lo" REPO=o/r PR=7 TRIES=2 BACKOFF_S=0 bash "$SD/ci-trigger.sh" live >"$T/lerr" 2>&1; echo $?; }
echo 'no json' > "$FAKE_PULL";                                                     : > "$T/lo"; eq "live: respuesta ilegible => rc 1 (fail-closed)" 1 "$(lrc)"; eq "live: ilegible => sin salida" '' "$(cat "$T/lo")"
case "$(cat "$T/lerr")" in *::error::*) ok ;; *) bad "live: ilegible => ::error::" "::error::" "$(cat "$T/lerr")" ;; esac
echo '{"draft":false,"labels":[]}' > "$FAKE_PULL"; FAKE_PULL_FAIL=1; : > "$T/lo"; : > "$FAKE_LOG"; eq "live: API caída => rc 1 (fail-closed)" 1 "$(lrc)"; eq "live: API caída => sin salida" '' "$(cat "$T/lo")"; eq "live: API caída => reintenta TRIES veces" 2 "$(grep -c 'pulls/7' "$FAKE_LOG" | tr -d ' ')"; unset FAKE_PULL_FAIL
echo '{"draft":null,"labels":[]}' > "$FAKE_PULL"; : > "$T/lo"; eq "live: draft no booleano => rc 1" 1 "$(lrc)"
echo '{"draft":false,"labels":[]}' > "$FAKE_PULL"; : > "$T/lo"; eq "live: respuesta buena => rc 0" 0 "$(lrc)"

# ---- run ----
runs_json() { # runs_json <id> <status> [path] [created_at]
  printf '{"workflow_runs":[{"id":%s,"status":"%s","path":"%s","created_at":"%s","run_attempt":%s}]}\n' "$1" "$2" "${3:-.github/workflows/ci.yml}" "${4:-2026-01-01T00:00:01Z}" "${5:-1}"; }
# R6: la ejecución lleva un vigilante (RUN_TIMEOUT, 30 s): si el script no termina (p. ej. N3 sin deadline) la prueba FALLA con rc 124 en vez de colgarse.
rn() { env -i PATH="$T/bin:$PATH" FAKE_LOG="$FAKE_LOG" FAKE_LABELS="$FAKE_LABELS" FAKE_RUNS="$FAKE_RUNS" FAKE_N="$FAKE_N" FAKE_RERUN_N="$FAKE_RERUN_N" FAKE_HEADS="$FAKE_HEADS" FAKE_HN="$FAKE_HN" ${FAKE_HEAD:+FAKE_HEAD=$FAKE_HEAD} ${FAKE_HEAD_FAIL:+FAKE_HEAD_FAIL=1} \
  ${FAKE_RERUN_FAILS:+FAKE_RERUN_FAILS=$FAKE_RERUN_FAILS} ${FAKE_LABEL_FAIL:+FAKE_LABEL_FAIL=$FAKE_LABEL_FAIL} \
  REPO=o/r PR=7 HEAD_SHA=abc SAME_REPO=true PR_USER=aleuse HEAD_REF=agent/x CI_GATING=on DRAFT=false WAIT_S=${WAIT_S:-3} POLL_S=1 TRIES=3 BACKOFF_S=0 "$@" bash "$SD/ci-trigger.sh" run >"$T/out" 2>&1 &
  local pid=$! wd rc; ( sleep "${RUN_TIMEOUT:-30}"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 & wd=$!
  wait "$pid" 2>/dev/null; rc=$?; kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null; [ "$rc" -eq 143 ] && rc=124; echo "$rc"; }
calls() { grep -c "$1" "$FAKE_LOG" || true; }

reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run: labeled ci:run con run terminado => 1 re-run" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run: 1 re-run del run 100" 1 "$(calls 'actions/runs/100/rerun')"; eq "run: no pone etiqueta en labeled" 0 "$(calls 'POST repos/o/r/issues/7/labels\|-X POST repos/o/r/issues/7/labels')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"
eq "run: ready_for_review => pone ci:run y re-run" "0" "$(rn ACTION=ready_for_review)"; eq "run: etiqueta puesta" 1 "$(calls 'issues/7/labels -f')"; eq "run: re-run pedido" 1 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 in_progress > "$FAKE_RUNS.1"; runs_json 100 in_progress > "$FAKE_RUNS.2"; runs_json 100 completed > "$FAKE_RUNS.3"; echo ci:run > "$FAKE_LABELS"
eq "run: espera a que termine el run en curso" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run: re-run tras la espera" 1 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 in_progress > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run (N3): el run sigue en curso tras la espera => NO falla (rc 0), sin re-run, con aviso" "0" "$(WAIT_S=2 rn ACTION=labeled LABEL=ci:run)"; eq "run (N3): sin re-run si sigue en curso" 0 "$(calls 'actions/runs/100/rerun')"; case "$(cat "$T/out")" in *::warning::*) ok ;; *) bad "run (N3): aviso" "::warning::" "$(cat "$T/out")" ;; esac
reset; echo '{"workflow_runs":[]}' > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run: no hay run del head => falla" "1" "$(WAIT_S=2 rn ACTION=labeled LABEL=ci:run)"
reset; runs_json 100 completed ".github/workflows/otro.yml" > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run: solo cuenta ci.yml (otro workflow no)" "1" "$(WAIT_S=2 rn ACTION=labeled LABEL=ci:run)"; eq "run: sin re-run de otro workflow" 0 "$(calls 'actions/runs/100/rerun')"
reset; printf '{"workflow_runs":[{"id":1,"status":"completed","path":".github/workflows/ci.yml","created_at":"2026-01-01T00:00:01Z"},{"id":2,"status":"completed","path":".github/workflows/ci.yml","created_at":"2026-01-01T00:00:09Z"}]}\n' > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run: con varios runs usa el más reciente" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run: re-run del 2" 1 "$(calls 'actions/runs/2/rerun')"; eq "run: no re-run del 1" 0 "$(calls 'actions/runs/1/rerun')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; : > "$FAKE_LABELS"
eq "run: etiqueta ya consumida => nada que hacer (sin re-run)" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run: sin re-run duplicado" 0 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"; FAKE_RERUN_FAILS=2
eq "run: el re-run reintenta y al 3.º sale" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run: 3 llamadas de re-run" 3 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"; FAKE_RERUN_FAILS=9
eq "run: re-run siempre falla => rc 1" "1" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run: 3 intentos y no más" 3 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; FAKE_LABEL_FAIL=1
eq "run: no pude poner la etiqueta => rc 1 sin re-run" "1" "$(rn ACTION=ready_for_review)"; eq "run: sin re-run si falló la etiqueta" 0 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run: etiqueta ajena => no llama a la API" "0" "$(rn ACTION=labeled LABEL=bug)"; eq "run: cero llamadas" 0 "$(wc -l < "$FAKE_LOG" | tr -d ' ')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"
eq "run: gating apagado => cero llamadas" "0" "$(rn ACTION=ready_for_review CI_GATING=off)"; eq "run: cero llamadas (gating off)" 0 "$(wc -l < "$FAKE_LOG" | tr -d ' ')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run: fork => cero llamadas" "0" "$(rn ACTION=labeled LABEL=ci:run SAME_REPO=false)"; eq "run: cero llamadas (fork)" 0 "$(wc -l < "$FAKE_LOG" | tr -d ' ')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run: la consulta de runs va filtrada por head y evento pull_request" "0" "$(rn ACTION=labeled LABEL=ci:run)"; case "$(grep 'actions/runs?' "$FAKE_LOG" | head -1)" in *head_sha=abc\&event=pull_request*) ok ;; *) bad "run: consulta por head_sha y event" "head_sha=abc&event=pull_request" "$(grep 'actions/runs?' "$FAKE_LOG" | head -1)" ;; esac

# N1: el head vivo cambió => aborta sin re-run (rc 0); no se puede leer => rc 1
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"; export FAKE_HEAD=def
eq "run (N1): head vivo distinto => aborta rc 0" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run (N1): sin re-run del head viejo" 0 "$(calls 'actions/runs/100/rerun')"; unset FAKE_HEAD
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"; export FAKE_HEAD_FAIL=1
eq "run (N1): head vivo ilegible => rc 1 (ruidoso), sin re-run" "1" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run (N1): sin re-run si no se lee el head" 0 "$(calls 'actions/runs/100/rerun')"; unset FAKE_HEAD_FAIL
# R1: el head cambia en MOMENTOS distintos (doble con secuencia de lecturas). Cada comprobación tiene su prueba:
#  - cambió antes de esperar: aborta SIN consultar runs (la 1.ª comprobación);  - cambió DURANTE la espera: sí consultó runs y aborta sin re-run (la 2.ª).
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"; printf 'def\n' > "$FAKE_HEADS"
eq "run (N1,R1): head cambiado antes de esperar => rc 0" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run (N1,R1): aborta antes de consultar runs (1.ª comprobación)" 0 "$(calls 'actions/runs?')"; eq "run (N1,R1): sin re-run" 0 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"; printf 'abc\ndef\n' > "$FAKE_HEADS"
eq "run (N1,R1): head cambia DURANTE la espera => rc 0" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run (N1,R1): sí esperó/consultó runs" 1 "$(calls 'actions/runs?')"; eq "run (N1,R1): sin re-run del head viejo (2.ª comprobación)" 0 "$(calls 'actions/runs/100/rerun')"; case "$(cat "$T/out")" in *"cambió durante la espera"*) ok ;; *) bad "run (N1,R1): mensaje de cambio durante la espera" "cambió durante la espera" "$(cat "$T/out")" ;; esac
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"; printf 'abc\nFAIL\n' > "$FAKE_HEADS"
eq "run (N1,R1): 2.ª lectura del head falla => rc 1 (ruidoso)" "1" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run (N1,R1): sin re-run si la 2.ª lectura falla" 0 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"; printf 'abc\nabc\n' > "$FAKE_HEADS"
eq "run (N1,R1): head estable en ambas lecturas => 1 re-run" "0" "$(rn ACTION=labeled LABEL=ci:run)"; eq "run (N1,R1): re-run pedido" 1 "$(calls 'actions/runs/100/rerun')"; eq "run (N1,R1): se leyó el head dos veces" 2 "$(grep -c 'jq .head.sha' "$FAKE_LOG" | tr -d ' ')"
# R6 (N3): el run nunca termina y la espera es corta => debe SALIR por deadline (rc 0 con aviso); si el script no tuviera deadline, el vigilante da rc 124 y esta prueba falla
reset; runs_json 100 in_progress > "$FAKE_RUNS.1"; echo ci:run > "$FAKE_LABELS"
eq "run (N3,R6): run eterno => termina por deadline (no cuelga; 124 = colgado)" "0" "$(WAIT_S=2 RUN_TIMEOUT=15 rn ACTION=labeled LABEL=ci:run)"
# N2: el POST se rechaza porque otro disparo ya lo pidió (run en curso o run_attempt nuevo): rc 0, sin devolver nada a borrador
reset; runs_json 100 completed > "$FAKE_RUNS.1"; runs_json 100 in_progress .github/workflows/ci.yml 2026-01-01T00:00:01Z 2 > "$FAKE_RUNS.2"; echo ci:run > "$FAKE_LABELS"; FAKE_RERUN_FAILS=9
eq "run (N2): re-run rechazado pero ya en curso (otro disparo) => rc 0" "0" "$(rn ACTION=ready_for_review)"; eq "run (N2): un solo intento de POST" 1 "$(calls 'actions/runs/100/rerun')"
reset; runs_json 100 completed > "$FAKE_RUNS.1"; runs_json 100 completed .github/workflows/ci.yml 2026-01-01T00:00:01Z 2 > "$FAKE_RUNS.2"; echo ci:run > "$FAKE_LABELS"; FAKE_RERUN_FAILS=9
eq "run (N2): rechazado y run_attempt subió (ya terminó otro intento) => rc 0" "0" "$(rn ACTION=labeled LABEL=ci:run)"
# nada de --undo (GITHUB_TOKEN no puede: convertPullRequestToDraft 403)
grep -v '^ *#' "$SD/ci-trigger.sh" | grep -q -- '--undo' && bad "sin --undo en ci-trigger.sh" ninguno hay || ok
# el script jamás usa workflow_dispatch (sus checks no cuentan para el check requerido)
grep -v '^ *#' "$SD/ci-trigger.sh" | grep -qE 'workflow run|workflow_dispatch|/dispatches' && bad "sin dispatch en ci-trigger.sh" "ninguno" "hay" || ok
echo "-- $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
