#!/usr/bin/env bash
# Pruebas de ci-plan.sh y ci-tree-status.sh (sin red: `gh` se sustituye por un doble; su contrato real lo prueba el piloto en GitHub).
# Idéntico en api, os y front (ver devx/tools/ci). Uso: bash .github/scripts/ci-plan.test.sh   [CI_HIST_DIR=<crudos> CI_HIST_REPO=<repo> para el replay de 30 días]
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1: esperado='$2' real='$3'"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1" "$2" "$3"; }
T=$(mktemp -d "${TMPDIR:-/tmp}/ci-plan-test.XXXXXX"); trap 'rm -rf "$T"' EXIT

plan() { env -i PATH="$PATH" "$@" bash "$SD/ci-plan.sh" | tr '\n' ' ' | sed 's/ $//'; }
# chk <nombre> <esperado "run=.. reason=.. consume=.."> VAR=valor...
chk() { local n=$1 e=$2; shift 2; eq "plan: $n" "$e" "$(plan "$@")"; }
PR="EVENT_NAME=pull_request"
AG="HEAD_REF=agent/x PR_USER=aleuse DRAFT=false LABELS=[]"
ON="CI_GATING=on"

# --- CI_GATING=on, rama de agente ---
chk "borrador opened no corre"           "run=false reason=draft consume=false"        $PR $ON $AG ACTION=opened DRAFT=true
chk "opened listo corre"                 "run=true reason=ready consume=false"         $PR $ON $AG ACTION=opened
chk "reopened listo corre"               "run=true reason=ready consume=false"         $PR $ON $AG ACTION=reopened
chk "ready_for_review corre"             "run=true reason=ready consume=false"         $PR $ON $AG ACTION=ready_for_review
chk "synchronize sin etiqueta no corre"  "run=false reason=no-label consume=false"     $PR $ON $AG ACTION=synchronize
chk "synchronize con ci:run corre+consume" "run=true reason=label consume=true"        $PR $ON $AG ACTION=synchronize 'LABELS=["ci:run"]'
chk "synchronize borrador con ci:run"    "run=false reason=draft consume=false"        $PR $ON $AG ACTION=synchronize DRAFT=true 'LABELS=["ci:run"]'
chk "labeled ci:run corre+consume"       "run=true reason=label consume=true"          $PR $ON $AG ACTION=labeled LABEL=ci:run 'LABELS=["ci:run"]'
chk "labeled otra etiqueta no corre"     "run=false reason=other-label consume=false"  $PR $ON $AG ACTION=labeled LABEL=foo 'LABELS=["foo"]'
chk "labeled otra con ci:run rezagada"   "run=false reason=other-label consume=false"  $PR $ON $AG ACTION=labeled LABEL=foo 'LABELS=["foo","ci:run"]'
chk "opened listo con ci:run previa"     "run=true reason=ready consume=true"          $PR $ON $AG ACTION=opened 'LABELS=["ci:run"]'
# B2: `labeled` ajena a ci:run es no-op ANTES de las ramas dependabot/humano (también en borrador); ci:run de dependabot/humano tampoco corre
DB="HEAD_REF=dependabot/npm/x PR_USER=dependabot[bot]"; HU="HEAD_REF=andres/x PR_USER=andres"
chk "B2 labeled dependencies de dependabot"  "run=false reason=other-label consume=false"  $PR $ON $AG $DB ACTION=labeled LABEL=dependencies 'LABELS=["dependencies"]'
chk "B2 labeled ci:run de dependabot"        "run=false reason=other-label consume=false"  $PR $ON $AG $DB ACTION=labeled LABEL=ci:run 'LABELS=["ci:run"]'
chk "B2 labeled bug de humano"               "run=false reason=other-label consume=false"  $PR $ON $AG $HU ACTION=labeled LABEL=bug 'LABELS=["bug"]'
chk "B2 labeled bug de humano en borrador"   "run=false reason=other-label consume=false"  $PR $ON $AG $HU ACTION=labeled LABEL=bug DRAFT=true 'LABELS=["bug"]'
chk "B2 labeled ci:run de humano (sin HUMANS)" "run=false reason=other-label consume=false" $PR $ON $AG $HU ACTION=labeled LABEL=ci:run 'LABELS=["ci:run"]'
chk "B2 labeled ci:run de humano HUMANS=on"  "run=true reason=label consume=true"          $PR $ON $AG $HU CI_GATING_HUMANS=on ACTION=labeled LABEL=ci:run 'LABELS=["ci:run"]'
chk "B2 labeled foo de agente en borrador"   "run=false reason=other-label consume=false"  $PR $ON $AG ACTION=labeled LABEL=foo DRAFT=true 'LABELS=["foo"]'
chk "B2 labeled ci:run de agente en borrador" "run=false reason=draft consume=false"       $PR $ON $AG ACTION=labeled LABEL=ci:run DRAFT=true 'LABELS=["ci:run"]'
chk "dependabot siempre corre"           "run=true reason=dependabot consume=false"    $PR $ON $AG HEAD_REF=dependabot/npm/x PR_USER=dependabot[bot] ACTION=synchronize
chk "humano sin HUMANS corre"            "run=true reason=human consume=false"         $PR $ON $AG HEAD_REF=andres/x PR_USER=andres ACTION=synchronize
chk "humano HUMANS=on synchronize no"    "run=false reason=no-label consume=false"     $PR $ON $AG HEAD_REF=andres/x PR_USER=andres ACTION=synchronize CI_GATING_HUMANS=on
chk "humano HUMANS=on opened corre"      "run=true reason=ready consume=false"         $PR $ON $AG HEAD_REF=andres/x PR_USER=andres ACTION=opened CI_GATING_HUMANS=on
chk "humano HUMANS=on borrador no"       "run=false reason=draft consume=false"        $PR $ON $AG HEAD_REF=andres/x PR_USER=andres ACTION=opened CI_GATING_HUMANS=on DRAFT=true
# --- D-01 diseño B2 (ci-trigger.yml): re-run pedido por el trigger. `gh run rerun` conserva el payload original (etiquetas/borrador viejos):
# el workflow lee el estado VIVO del PR (LIVE_DRAFT, LIVE_LABELS) y RERUN=true solo si run_attempt > 1. Solo una PR bajo gating, lista y con
# ci:run VIVA fuerza la corrida; todo lo demás cae a la lógica de siempre (fail-safe: sin dato vivo => decisión del payload).
RR="RERUN=true"; LV='LIVE_LABELS=["ci:run"]'
chk "B2 rerun listo con ci:run viva (payload synchronize sin etiqueta)" "run=true reason=rerun-label consume=true" $PR $ON $AG $RR ACTION=synchronize LIVE_DRAFT=false "$LV"
chk "B2 rerun tras borrador->listo (payload opened borrador)"          "run=true reason=rerun-label consume=true" $PR $ON $AG $RR ACTION=opened DRAFT=true LIVE_DRAFT=false "$LV"
chk "B2 rerun con payload ya listo y sin etiqueta (opened)"            "run=true reason=rerun-label consume=true" $PR $ON $AG $RR ACTION=opened LIVE_DRAFT=false "$LV"
chk "B2 rerun sigue en borrador: no corre (cae al payload)"            "run=false reason=draft consume=false"     $PR $ON $AG $RR ACTION=opened DRAFT=true LIVE_DRAFT=true "$LV"
# B1: re-run con payload de borrador jamás da verde por `draft` salvo LIVE_DRAFT=true confirmado
chk "B1 rerun payload borrador, vivo listo sin etiqueta: no-label (rojo)" "run=false reason=no-label consume=false" $PR $ON $AG $RR ACTION=opened DRAFT=true LIVE_DRAFT=false 'LIVE_LABELS=[]'
chk "B1 rerun payload borrador, dato vivo AUSENTE (GET falló): no-label"   "run=false reason=no-label consume=false" $PR $ON $AG $RR ACTION=opened DRAFT=true
chk "B1 rerun payload borrador, LIVE_DRAFT ilegible: no-label"             "run=false reason=no-label consume=false" $PR $ON $AG $RR ACTION=opened DRAFT=true LIVE_DRAFT=quizas 'LIVE_LABELS=["ci:run"]'
chk "B1 rerun payload borrador, vivo listo con otra etiqueta: no-label"    "run=false reason=no-label consume=false" $PR $ON $AG $RR ACTION=opened DRAFT=true LIVE_DRAFT=false 'LIVE_LABELS=["foo"]'
chk "B1 rerun payload borrador, LIVE_DRAFT=true confirmado: draft"         "run=false reason=draft consume=false"    $PR $ON $AG $RR ACTION=opened DRAFT=true LIVE_DRAFT=true 'LIVE_LABELS=["ci:run"]'
chk "B1 rerun payload borrador, vivo listo + ci:run: corre"                "run=true reason=rerun-label consume=true" $PR $ON $AG $RR ACTION=opened DRAFT=true LIVE_DRAFT=false "$LV"
chk "B1 rerun humano sin HUMANS (no gated): payload borrador no cambia"    "run=true reason=human consume=false"     $PR $ON $AG $HU $RR ACTION=opened DRAFT=true
chk "B1 rerun con gating apagado y payload borrador: como siempre"         "run=true reason=gating-off consume=false" $PR $AG $RR ACTION=opened DRAFT=true
chk "B2 rerun sin etiqueta viva ni payload: no corre"                  "run=false reason=no-label consume=false"  $PR $ON $AG $RR ACTION=synchronize LIVE_DRAFT=false 'LIVE_LABELS=[]'
chk "B2 rerun con otra etiqueta viva: no corre"                        "run=false reason=no-label consume=false"  $PR $ON $AG $RR ACTION=synchronize LIVE_DRAFT=false 'LIVE_LABELS=["foo"]'
chk "B2 rerun sin dato vivo (API caída): decisión del payload"         "run=false reason=no-label consume=false"  $PR $ON $AG $RR ACTION=synchronize
chk "B2 rerun con dato vivo ilegible: decisión del payload"            "run=false reason=no-label consume=false"  $PR $ON $AG $RR ACTION=synchronize LIVE_DRAFT=false 'LIVE_LABELS=no-es-json'
chk "B2 rerun manual de un run que ya corrió (payload con etiqueta)"   "run=true reason=label consume=true"      $PR $ON $AG $RR ACTION=synchronize 'LABELS=["ci:run"]' LIVE_DRAFT=false 'LIVE_LABELS=[]'
chk "B2 rerun manual de un opened listo, etiqueta ya consumida"        "run=true reason=ready consume=false"      $PR $ON $AG $RR ACTION=opened LIVE_DRAFT=false 'LIVE_LABELS=[]'
chk "B2 sin RERUN (primer intento) la etiqueta viva no cuenta"         "run=false reason=no-label consume=false"  $PR $ON $AG ACTION=synchronize LIVE_DRAFT=false "$LV"
chk "B2 RERUN=false no aplica lo vivo"                                 "run=false reason=no-label consume=false"  $PR $ON $AG RERUN=false ACTION=synchronize LIVE_DRAFT=false "$LV"
chk "B2 rerun dependabot: siempre corre, sin consumir"                 "run=true reason=dependabot consume=false" $PR $ON $AG $DB $RR ACTION=synchronize LIVE_DRAFT=false "$LV"
chk "B2 rerun humano sin HUMANS: corre como siempre"                   "run=true reason=human consume=false"      $PR $ON $AG $HU $RR ACTION=synchronize LIVE_DRAFT=false "$LV"
chk "D-02 rerun humano HUMANS=on con ci:run viva"                      "run=true reason=rerun-label consume=true" $PR $ON $AG $HU $RR CI_GATING_HUMANS=on ACTION=synchronize LIVE_DRAFT=false "$LV"
chk "D-02 rerun humano HUMANS=on sin etiqueta: no corre"               "run=false reason=no-label consume=false"  $PR $ON $AG $HU $RR CI_GATING_HUMANS=on ACTION=synchronize LIVE_DRAFT=false 'LIVE_LABELS=[]'
chk "B2 rerun con gating apagado: decisión de siempre"                 "run=true reason=gating-off consume=false" $PR $AG $RR ACTION=synchronize LIVE_DRAFT=false "$LV"
chk "B2 rerun con gating=off explícito"                                "run=true reason=gating-off consume=false" $PR CI_GATING=off $AG $RR ACTION=synchronize LIVE_DRAFT=false "$LV"
chk "B2 push ignora RERUN/LIVE"                                        "run=true reason=always consume=false"     EVENT_NAME=push $ON $RR LIVE_DRAFT=false "$LV"
# --- apagado (variable sin definir, vacía o con otro valor): idéntico al comportamiento actual ---
for g in UNSET CI_GATING= CI_GATING=off CI_GATING=ON CI_GATING=true CI_GATING=yes; do
  e() { [ "$g" = UNSET ] && echo "" || echo "$g"; }
  for a in opened synchronize reopened; do
    for d in true false; do chk "apagado($g) $a draft=$d corre" "run=true reason=gating-off consume=false" $PR $(e) $AG ACTION=$a DRAFT=$d 'LABELS=["ci:run"]'; done
  done
  for a in labeled ready_for_review; do chk "apagado($g) $a sin efecto" "run=false reason=noop-off consume=false" $PR $(e) $AG ACTION=$a LABEL=ci:run 'LABELS=["ci:run"]'; done
done
# --- D-08: solo-docs (CI_DOCS_ONLY=on y DOCS_ONLY=true calculado por ci-docs-only.sh sobre el diff COMPLETO del PR) ---
DO="CI_DOCS_ONLY=on DOCS_ONLY=true"
for a in opened synchronize reopened; do
  chk "docs-only $a (gating apagado)" "run=false reason=docs-only consume=false" $PR $AG ACTION=$a $DO
  chk "docs-only $a (gating on, con ci:run)" "run=false reason=docs-only consume=false" $PR $ON $AG ACTION=$a $DO 'LABELS=["ci:run"]'
  chk "docs-only $a dependabot" "run=false reason=docs-only consume=false" $PR $AG HEAD_REF=dependabot/x PR_USER=dependabot[bot] ACTION=$a $DO
done
chk "docs-only: CI_DOCS_ONLY sin definir no cambia nada" "run=true reason=gating-off consume=false" $PR $AG ACTION=opened DOCS_ONLY=true
for v in CI_DOCS_ONLY= CI_DOCS_ONLY=off CI_DOCS_ONLY=ON CI_DOCS_ONLY=true CI_DOCS_ONLY=yes; do
  chk "docs-only: $v no cambia nada" "run=true reason=gating-off consume=false" $PR $AG ACTION=opened $v DOCS_ONLY=true
done
for v in DOCS_ONLY=false DOCS_ONLY= DOCS_ONLY=TRUE DOCS_ONLY=1; do
  chk "docs-only: $v corre todo (falla cerrado)" "run=true reason=gating-off consume=false" $PR $AG ACTION=opened CI_DOCS_ONLY=on $v
done
chk "docs-only: DOCS_ONLY sin definir corre todo" "run=true reason=gating-off consume=false" $PR $AG ACTION=opened CI_DOCS_ONLY=on
chk "docs-only: gating on, no docs, ready corre" "run=true reason=ready consume=false" $PR $ON $AG ACTION=opened CI_DOCS_ONLY=on DOCS_ONLY=false
for ev in push workflow_dispatch schedule; do chk "docs-only: $ev nunca se omite" "run=true reason=always consume=false" EVENT_NAME=$ev $DO; done
chk "docs-only: push con TREE_SKIP no cambia" "run=false reason=tested-tree consume=false" EVENT_NAME=push TREE_SKIP=on TESTED=true $DO
# --- push / dispatch / schedule ---
for ev in push workflow_dispatch schedule merge_group; do chk "$ev corre (on)" "run=true reason=always consume=false" EVENT_NAME=$ev $ON; chk "$ev corre (sin var)" "run=true reason=always consume=false" EVENT_NAME=$ev; done
chk "push TREE_SKIP=on árbol probado"   "run=false reason=tested-tree consume=false" EVENT_NAME=push TREE_SKIP=on TESTED=true
chk "push TREE_SKIP=on árbol no probado" "run=true reason=always consume=false"      EVENT_NAME=push TREE_SKIP=on TESTED=false
chk "push sin TREE_SKIP ignora TESTED"   "run=true reason=always consume=false"      EVENT_NAME=push TESTED=true
chk "dispatch ignora TREE_SKIP"          "run=true reason=always consume=false"      EVENT_NAME=workflow_dispatch TREE_SKIP=on TESTED=true
chk "TREE_SKIP no afecta a PR"           "run=true reason=gating-off consume=false"  $PR $AG ACTION=opened TREE_SKIP=on TESTED=true

# --- veredicto de ci-gate: verdict ---
vd() { env -i PATH="$PATH" "$@" bash "$SD/ci-tree-status.sh" verdict | sed -n 's/^state=//p'; }
v()  { local n=$1 e=$2; shift 2; eq "gate: $n" "$e" "$(vd "$@")"; }
R="PLAN_RESULT=success"
v "run, todo success"              success $R PLAN_RUN=true NEEDS_RESULTS="success success"
v "run, success y skipped propio"  success $R PLAN_RUN=true NEEDS_RESULTS="success skipped success"
v "run, un failure"                failure $R PLAN_RUN=true NEEDS_RESULTS="success failure"
v "run, un cancelled"              failure $R PLAN_RUN=true NEEDS_RESULTS="cancelled success"
v "plan falló"                     failure PLAN_RESULT=failure PLAN_RUN=true NEEDS_RESULTS="success"
v "plan sin salida (cierra en rojo)" failure PLAN_RESULT=success NEEDS_RESULTS="success"
v "borrador con gating on: rojo por defecto (H2)" failure $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none CI_GATING=on
v "borrador con gating apagado: verde (paridad con la base)" success $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none
v "push con árbol probado"         success $R PLAN_RUN=false PLAN_REASON=tested-tree HEAD_STATE=none
v "LISTO SIN CORRIDA EN EL HEAD ROJO" failure $R PLAN_RUN=false PLAN_REASON=no-label HEAD_STATE=none CI_GATING=on
v "listo sin corrida, head pendiente" failure $R PLAN_RUN=false PLAN_REASON=no-label HEAD_STATE=pending CI_GATING=on
v "listo sin corrida, head probado verde" success $R PLAN_RUN=false PLAN_REASON=no-label HEAD_STATE=passed CI_GATING=on
v "listo sin corrida, head probado rojo"  failure $R PLAN_RUN=false PLAN_REASON=no-label HEAD_STATE=failed CI_GATING=on
v "otra etiqueta tras rojo no tapa"       failure $R PLAN_RUN=false PLAN_REASON=other-label HEAD_STATE=failed CI_GATING=on
v "otra etiqueta tras verde"              success $R PLAN_RUN=false PLAN_REASON=other-label HEAD_STATE=passed CI_GATING=on
v "otra etiqueta sin corrida previa"      failure $R PLAN_RUN=false PLAN_REASON=other-label HEAD_STATE=none CI_GATING=on
v "apagado noop, head none"        success $R PLAN_RUN=false PLAN_REASON=noop-off HEAD_STATE=none
v "apagado noop, head pending"     success $R PLAN_RUN=false PLAN_REASON=noop-off HEAD_STATE=pending
v "apagado noop, head failed"      failure $R PLAN_RUN=false PLAN_REASON=noop-off HEAD_STATE=failed
v "apagado noop, head passed"      success $R PLAN_RUN=false PLAN_REASON=noop-off HEAD_STATE=passed
v "docs-only: verde por diseño"      success $R PLAN_RUN=false PLAN_REASON=docs-only HEAD_STATE=none CI_GATING=on
v "docs-only: verde con gating off"  success $R PLAN_RUN=false PLAN_REASON=docs-only HEAD_STATE=failed
v "docs-only: plan caido sigue rojo" failure PLAN_RESULT=failure PLAN_RUN=false PLAN_REASON=docs-only HEAD_STATE=none
v "motivo desconocido cierra rojo" failure $R PLAN_RUN=false PLAN_REASON=zzz HEAD_STATE=none CI_GATING=on
# D-01 (H2 del sandbox): con CI_GATING=on el borrador sale ROJO POR DEFECTO (fail-safe si ci-trigger no corre al pasar a listo); solo DRAFT_RED=off lo apaga
v "DRAFT_RED sin definir: borrador rojo"  failure $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none CI_GATING=on
v "DRAFT_RED on: borrador rojo"          failure $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none CI_GATING=on DRAFT_RED=on
v "DRAFT_RED vacío (var sin definir en Actions): borrador rojo" failure $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none CI_GATING=on DRAFT_RED=
v "DRAFT_RED off: borrador verde"        success $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none CI_GATING=on DRAFT_RED=off
v "DRAFT_RED basura (no off): borrador rojo" failure $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none CI_GATING=on DRAFT_RED=Off
for dr in on off ""; do
  v "gating apagado, DRAFT_RED='$dr': borrador verde (igual que la base)" success $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none CI_GATING=off DRAFT_RED=$dr
  v "gating sin definir, DRAFT_RED='$dr': borrador verde (igual que la base)" success $R PLAN_RUN=false PLAN_REASON=draft HEAD_STATE=none DRAFT_RED=$dr
done
v "DRAFT_RED no afecta tested-tree"   success $R PLAN_RUN=false PLAN_REASON=tested-tree HEAD_STATE=none CI_GATING=on
v "DRAFT_RED no afecta a run=true"    success $R PLAN_RUN=true NEEDS_RESULTS="success success" CI_GATING=on
M=$(env -i PATH="$PATH" $R PLAN_RUN=false PLAN_REASON=no-label HEAD_STATE=none CI_GATING=on bash "$SD/ci-tree-status.sh" verdict | sed -n 's/^message=//p')
case "$M" in *ci:run*) ok ;; *) bad "mensaje menciona ci:run" "…ci:run…" "$M" ;; esac

# --- EXP-15 ampliado: propiedades exhaustivas del veredicto (sin falso verde) ---
ex=0
for run in true false; do for reason in draft tested-tree docs-only noop-off no-label other-label always ready label gating-off; do for hs in passed failed pending none; do for g in on off; do for res in "success success" "success skipped" "failure success" "cancelled skipped"; do
  got=$(vd PLAN_RESULT=success PLAN_RUN=$run PLAN_REASON=$reason HEAD_STATE=$hs CI_GATING=$g NEEDS_RESULTS="$res"); want=""
  if [ $run = true ]; then case "$res" in *failure* | *cancelled*) want=failure ;; *) want=success ;; esac
  else case $reason in
    draft) if [ $g = on ]; then want=failure; else want=success; fi ;;   # H2: borrador rojo por defecto con gating on
    tested-tree | docs-only) want=success ;;
    noop-off | no-label | other-label)
      if [ $hs = failed ]; then want=failure; elif [ $hs = passed ]; then want=success
      elif [ $reason = noop-off ] || [ $g != on ]; then want=success; else want=failure; fi ;;
    *) want=failure ;;
  esac; fi
  ex=$((ex+1)); eq "exhaustivo $run/$reason/$hs/$g/$res" "$want" "$got"
done; done; done; done; done
# P1: ningún PR listo con gating on y sin corrida en el head (none/pending) puede quedar en verde
for reason in no-label other-label; do for hs in none pending; do eq "P1 listo sin corrida ($reason/$hs) es rojo" failure "$(vd PLAN_RESULT=success PLAN_RUN=false PLAN_REASON=$reason HEAD_STATE=$hs CI_GATING=on)"; done; done
echo "info EXP-15 ampliado: $ex combinaciones del veredicto"

# --- head-state con un `gh` de doble (devuelve check-runs en JSONL) ---
mkdir -p "$T/bin"; cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG"
case "$*" in
  *check-runs*) cat "$FAKE_CHECKS" ;;
  *git/commits/*) echo TREE123 ;;
  *"/pulls"*) echo HEAD1 ;;
  *statuses?per_page*) cat "$FAKE_STATUSES" ;;
esac
GH
chmod +x "$T/bin/gh"; export FAKE_LOG=$T/log FAKE_CHECKS=$T/checks FAKE_STATUSES=$T/statuses; : > "$FAKE_LOG"
SH1="Test shard 1/3"; SH2="Test shard 2/3"; SH3="Test shard 3/3"
hs() { env -i PATH="$T/bin:$PATH" FAKE_LOG="$FAKE_LOG" FAKE_CHECKS="$FAKE_CHECKS" REPO=o/r HEAD_SHA=abc CI_CHECKS="Lint,$SH1,$SH2,$SH3,Build" CI_ANCHOR="$SH1,$SH2,$SH3" bash "$SD/ci-tree-status.sh" head-state; }
cr() { printf '{"name":"%s","status":"%s","conclusion":%s,"started_at":"%s"}\n' "$1" "$2" "$3" "$4"; }
S='"success"'; F='"failure"'; K='"skipped"'; C='"cancelled"'; N=null
t1=2026-01-01T00:00:01Z; t2=2026-01-01T00:00:02Z; t9=2026-01-01T00:00:09Z
shards() { for s in "$SH1" "$SH2" "$SH3"; do cr "$s" completed "$1" "$2"; done; }
{ shards "$S" $t1; cr Lint completed "$S" $t1; } > "$FAKE_CHECKS";                              eq "head: todo verde" passed "$(hs)"
{ shards "$S" $t1; cr Lint completed "$F" $t1; } > "$FAKE_CHECKS";                              eq "head: Lint rojo" failed "$(hs)"
{ shards "$S" $t1; shards "$K" $t9; } > "$FAKE_CHECKS";                                          eq "head: un run vacío posterior (shards skipped) no tapa" passed "$(hs)"
{ shards "$F" $t1; shards "$K" $t9; } > "$FAKE_CHECKS";                                          eq "head: un run vacío posterior no tapa un rojo" failed "$(hs)"
{ shards "$F" $t1; shards "$S" $t9; } > "$FAKE_CHECKS";                                          eq "head: rerun verde posterior" passed "$(hs)"
{ shards "$S" $t1; shards "$C" $t9; } > "$FAKE_CHECKS";                                          eq "head: cancelado posterior" failed "$(hs)"
{ shards "$K" $t1; } > "$FAKE_CHECKS";                                                           eq "head: solo omitidos" none "$(hs)"
: > "$FAKE_CHECKS";                                                                              eq "head: sin checks" none "$(hs)"
{ shards "$S" $t1; cr Lint in_progress "$N" $t1; } > "$FAKE_CHECKS";                             eq "head: pendiente" pending "$(hs)"
{ shards "$S" $t1; cr ci-gate completed "$F" $t9; } > "$FAKE_CHECKS";                           eq "head: ci-gate no cuenta" passed "$(hs)"
{ cr Lint completed "$S" $t1; } > "$FAKE_CHECKS";                                                eq "head: sin ancla (shards)" none "$(hs)"
{ cr "$SH1" completed "$S" $t1; cr "$SH2" completed "$S" $t1; cr Lint completed "$S" $t1; } > "$FAKE_CHECKS"; eq "head: ancla incompleta (falta un shard)" none "$(hs)"
# B1: el `Test` agregador de un run no-op queda en success y NO cuenta (ni como ancla ni para tapar)
{ cr Test completed "$S" $t9; cr Lint completed "$K" $t9; cr Build completed "$K" $t9; shards "$K" $t9; } > "$FAKE_CHECKS"; eq "B1 PR listo sin corrida real: Test verde de un run no-op => none" none "$(hs)"
{ shards "$K" $t9; cr Test completed "$S" $t9; } > "$FAKE_CHECKS";                              eq "B1 solo Test verde => none" none "$(hs)"
{ cr "$SH1" completed "$F" $t1; cr "$SH2" completed "$S" $t1; cr "$SH3" completed "$S" $t1; cr Lint completed "$S" $t1; cr Test completed "$F" $t2; cr Lint completed "$K" $t9; cr Test completed "$S" $t9; shards "$K" $t9; } > "$FAKE_CHECKS"; eq "B1 shard rojo + Test verde posterior => failed" failed "$(hs)"
CI_CHECKS_ENV=$(sed -n 's/^ *CI_CHECKS: //p' "$SD/../workflows/ci.yml")
case ",$CI_CHECKS_ENV," in *,Test,*) bad "B1 ci.yml: CI_CHECKS no lista Test" "sin Test" "$CI_CHECKS_ENV" ;; *) ok ;; esac

# --- publish / tested (doble de gh) ---
: > "$FAKE_LOG"
env -i PATH="$T/bin:$PATH" FAKE_LOG="$FAKE_LOG" REPO=o/r HEAD_SHA=HEAD1 MERGE_SHA=MRG bash "$SD/ci-tree-status.sh" publish >/dev/null
L=$(cat "$FAKE_LOG"); case "$L" in *statuses/HEAD1*context=tested-tree*description=TREE123*|*statuses/HEAD1*description=TREE123*context=tested-tree*) ok ;; *) bad "publish: estado tested-tree con el árbol" "statuses/HEAD1 ctx+TREE123" "$L" ;; esac
case "$L" in *state=success*) ok ;; *) bad "publish: state=success" "state=success" "$L" ;; esac
tt() { env -i PATH="$T/bin:$PATH" FAKE_LOG="$FAKE_LOG" FAKE_STATUSES="$FAKE_STATUSES" REPO=o/r SHA=PUSH bash "$SD/ci-tree-status.sh" tested; }
echo TREE123 > "$FAKE_STATUSES"; eq "tested: árbol coincide" true "$(tt)"
echo OTHER > "$FAKE_STATUSES";   eq "tested: árbol distinto" false "$(tt)"
: > "$FAKE_STATUSES";            eq "tested: sin estado" false "$(tt)"

# --- RPL: con CI_GATING sin definir las decisiones son idénticas a las de hoy sobre los eventos reales de 30 días ---
H=${CI_HIST_DIR:-}; RP=${CI_HIST_REPO:-standar-insurance-app}
if [ -f "$H/runs_$RP.jsonl" ] && [ -f "$H/prs_$RP.jsonl" ]; then
  jq -rs --slurpfile prs <(jq -c . "$H/prs_$RP.jsonl") '
    ($prs | map({(.head_ref): .}) | add) as $by
    | map(select(.name=="CI")) | sort_by(.created_at)
    | reduce .[] as $r ({seen:{}, out:[]};
        if $r.event=="pull_request" then
          ($by[$r.head_branch] // {}) as $p
          | .out += [["pull_request", (if .seen[$r.head_branch] then "synchronize" else "opened" end), ($p.draft // false), $r.head_branch, ($p.user // "unknown")]]
          | .seen[$r.head_branch]=true
        else .out += [[$r.event, "", false, $r.head_branch, ""]] end)
    | .out[] | @tsv' <(cat "$H/runs_$RP.jsonl") > "$T/events.tsv"
  N=$(wc -l < "$T/events.tsv"); [ "$N" -gt 500 ] && ok || bad "replay: eventos reales" ">500" "$N"
  for variant in UNSET CI_GATING= CI_GATING=off; do
    : > "$T/out.$variant"
    while IFS=$'\t' read -r ev ac dr hr us; do
      env -i PATH="$PATH" $( [ "$variant" = UNSET ] || echo "$variant" ) EVENT_NAME="$ev" ACTION="$ac" DRAFT="$dr" HEAD_REF="$hr" PR_USER="$us" LABELS='[]' bash "$SD/ci-plan.sh" | tr '\n' ' ' >> "$T/out.$variant"; echo >> "$T/out.$variant"
    done < "$T/events.tsv"
  done
  eq "replay: sin variable == vacía" "$(shasum < "$T/out.UNSET")" "$(shasum < "$T/out.CI_GATING=")"
  eq "replay: sin variable == off"   "$(shasum < "$T/out.UNSET")" "$(shasum < "$T/out.CI_GATING=off")"
  eq "replay: ninguna corrida omitida (decisión de hoy: corre todo)" 0 "$(grep -c 'run=false' "$T/out.UNSET")"
  while IFS=$'\t' read -r ev ac dr hr us; do
    env -i PATH="$PATH" CI_GATING=on EVENT_NAME="$ev" ACTION="$ac" DRAFT="$dr" HEAD_REF="$hr" PR_USER="$us" LABELS='[]' bash "$SD/ci-plan.sh" | sed -n 1p; done < "$T/events.tsv" > "$T/out.on"
  # eventos nuevos (sintéticos: no existen en la historia): con CI_GATING apagado `labeled`/`ready_for_review` no corren nada en ninguna rama real
  # y con CI_GATING=on `labeled` ajena a ci:run tampoco, sea quien sea el autor
  awk -F'\t' 'NR%5==1 && $1=="pull_request"' "$T/events.tsv" > "$T/pr-events.tsv"; NS=$(wc -l < "$T/pr-events.tsv")
  while IFS=$'\t' read -r ev ac dr hr us; do
    for na in labeled ready_for_review; do
      for variant in UNSET CI_GATING=off; do
        eq "replay sintético: $na apagado($variant) $hr" "run=false reason=noop-off consume=false" "$(plan EVENT_NAME=pull_request ACTION=$na LABEL=ci:run DRAFT="$dr" HEAD_REF="$hr" PR_USER="$us" 'LABELS=["ci:run"]' $( [ "$variant" = UNSET ] || echo "$variant" ))"
      done
    done
    eq "replay sintético: labeled ajena encendido $hr" "run=false reason=other-label consume=false" "$(plan EVENT_NAME=pull_request ACTION=labeled LABEL=zzz DRAFT="$dr" HEAD_REF="$hr" PR_USER="$us" 'LABELS=["zzz"]' CI_GATING=on)"
  done < "$T/pr-events.tsv"
  echo "info replay sintético: $NS ramas reales x (labeled, ready_for_review)"
  echo "info replay $RP: $N runs; con CI_GATING=on omitiría $(grep -c false "$T/out.on") de $(grep -c . "$T/out.on")"
  [ "$(grep -c false "$T/out.on")" -gt 0 ] && ok || bad "replay: encendido omite algo" ">0" 0
else echo "AVISO replay de 30 dias OMITIDO: CI_HIST_DIR=${H:-<sin definir>} sin runs_$RP.jsonl/prs_$RP.jsonl (define CI_HIST_DIR=<crudos> CI_HIST_REPO=<repo> para ejecutarlo)"; fi

echo "-- $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
