#!/usr/bin/env bash
# Pruebas de grouped-only.sh (D-03). Sin red. Idéntico en api/os/front. Uso: bash .github/scripts/grouped-only.test.sh
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd); PASS=0; FAIL=0
eq() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: esperado='$2' real='$3'"; fi; }
run() { env -i PATH="$PATH" "$@" bash "$SD/grouped-only.sh" | head -1; }   # solo la linea state=
msg() { env -i PATH="$PATH" "$@" bash "$SD/grouped-only.sh" | sed -n 2p; }
chk() { local n=$1 e=$2; shift 2; eq "$n" "state=$e" "$(run "$@")"; }
AG=HEAD_REF=agent/x
EV_L='[{"event":"labeled","label":"group","actor":"lead","created_at":"2026-12-18T10:00:00Z"}]'
EV_A='[{"event":"labeled","label":"group","actor":"agente-bot","created_at":"2026-12-18T10:00:00Z"}]'
# --- sin verificacion de actor (GROUP_LABELERS vacio) ---
chk "humano no aplica"                 success HEAD_REF=andres/x 'LABELS=[]'
chk "dependabot no aplica"             success HEAD_REF=dependabot/npm/x 'LABELS=[]'
chk "rama vacia no aplica"             success 'LABELS=[]'
chk "agent sin group falla"            failure $AG 'LABELS=[]'
chk "agent con otras etiquetas falla"  failure $AG 'LABELS=["ci:run","integrator"]'
chk "agent con group pasa"             success $AG 'LABELS=["group"]'
chk "agent con group y otras pasa"     success $AG 'LABELS=["ci:run","group"]'
chk "etiqueta parecida no cuenta"      failure $AG 'LABELS=["grouped","groups"]'
chk "agent/ anidado cuenta"            failure HEAD_REF=agent/a/b 'LABELS=[]'
chk "prefijo parecido no cuenta"       success HEAD_REF=agents/x 'LABELS=[]'
chk "fix/ sin etiqueta no aplica (mata ampliar el prefijo)" success HEAD_REF=fix/x 'LABELS=[]'
chk "feature/agent/ sin etiqueta no aplica"  success HEAD_REF=feature/agent/x 'LABELS=[]'
chk "Agent/ (mayusculas) sin etiqueta falla: startsWith() del workflow no distingue" failure HEAD_REF=Agent/x 'LABELS=[]'
chk "AGENT/ con group pasa"            success HEAD_REF=AGENT/x 'LABELS=["group"]'
chk "GROUP_LABEL propio"               success $AG GROUP_LABEL=agrupado 'LABELS=["agrupado"]'
chk "LABELS invalido falla cerrado"    failure $AG 'LABELS=no-es-json'
# --- con verificacion de actor ---
chk "L pone group: pasa"               success $AG 'LABELS=["group"]' GROUP_LABELERS=lead "EVENTS=$EV_L"
chk "agente pone group: falla"         failure $AG 'LABELS=["group"]' GROUP_LABELERS=lead "EVENTS=$EV_A"
chk "lista con espacios"               success $AG 'LABELS=["group"]' "GROUP_LABELERS=otro, lead " "EVENTS=$EV_L"
chk "login con otra capitalizacion: GitHub no distingue, pasa" success $AG 'LABELS=["group"]' GROUP_LABELERS=Lead "EVENTS=$EV_L"
chk "sin eventos: falla cerrado"       failure $AG 'LABELS=["group"]' GROUP_LABELERS=lead 'EVENTS=[]'
chk "EVENTS invalido: falla cerrado"   failure $AG 'LABELS=["group"]' GROUP_LABELERS=lead 'EVENTS=xx'
chk "sin EVENTS: falla cerrado"        failure $AG 'LABELS=["group"]' GROUP_LABELERS=lead
chk "agente re-etiqueta tras L: falla" failure $AG 'LABELS=["group"]' GROUP_LABELERS=lead \
  'EVENTS=[{"event":"labeled","label":"group","actor":"lead","created_at":"2026-12-18T10:00:00Z"},{"event":"unlabeled","label":"group","actor":"agente-bot","created_at":"2026-12-18T11:00:00Z"},{"event":"labeled","label":"group","actor":"agente-bot","created_at":"2026-12-18T11:01:00Z"}]'
chk "L re-etiqueta tras agente: pasa"  success $AG 'LABELS=["group"]' GROUP_LABELERS=lead \
  'EVENTS=[{"event":"labeled","label":"group","actor":"agente-bot","created_at":"2026-12-18T10:00:00Z"},{"event":"unlabeled","label":"group","actor":"lead","created_at":"2026-12-18T11:00:00Z"},{"event":"labeled","label":"group","actor":"lead","created_at":"2026-12-18T11:01:00Z"}]'
chk "ultimo evento unlabeled: falla"   failure $AG 'LABELS=["group"]' GROUP_LABELERS=lead \
  'EVENTS=[{"event":"labeled","label":"group","actor":"lead","created_at":"2026-12-18T10:00:00Z"},{"event":"unlabeled","label":"group","actor":"lead","created_at":"2026-12-18T11:00:00Z"}]'
chk "otra etiqueta de agente no cuenta" success $AG 'LABELS=["group","ci:run"]' GROUP_LABELERS=lead \
  'EVENTS=[{"event":"labeled","label":"group","actor":"lead","created_at":"2026-12-18T10:00:00Z"},{"event":"labeled","label":"ci:run","actor":"agente-bot","created_at":"2026-12-18T12:00:00Z"}]'
chk "github-actions[bot] no es L"      failure $AG 'LABELS=["group"]' GROUP_LABELERS=lead \
  'EVENTS=[{"event":"labeled","label":"group","actor":"github-actions[bot]","created_at":"2026-12-18T10:00:00Z"}]'
# identidad compartida: si L y agente son el mismo login, NO se distingue (limite declarado)
chk "LIMITE identidad compartida: pasa" success $AG 'LABELS=["group"]' GROUP_LABELERS=aleuse \
  'EVENTS=[{"event":"labeled","label":"group","actor":"aleuse","created_at":"2026-12-18T10:00:00Z"}]'
# actor en mayusculas: GitHub no distingue mayusculas en logins; ni el actor ni la lista deben evadir ni romper la comparacion
chk "actor en MAYUSCULAS, lista en minusculas" success $AG 'LABELS=["group"]' GROUP_LABELERS=lead \
  'EVENTS=[{"event":"labeled","label":"group","actor":"LEAD","created_at":"2026-12-18T10:00:00Z"}]'
chk "actor Mixto, lista en MAYUSCULAS con espacios" success $AG 'LABELS=["group"]' "GROUP_LABELERS=other, LEAD " \
  'EVENTS=[{"event":"labeled","label":"group","actor":"Lead","created_at":"2026-12-18T10:00:00Z"}]'
chk "actor en MAYUSCULAS que no esta en la lista" failure $AG 'LABELS=["group"]' GROUP_LABELERS=lead \
  'EVENTS=[{"event":"labeled","label":"group","actor":"AGENTE-BOT","created_at":"2026-12-18T10:00:00Z"}]'
# mensajes
eq "mensaje sin group" "message=PR de rama agent/* sin la etiqueta 'group': los agentes empujan ramas; L abre el PR agrupador y pone 'group'" "$(msg $AG 'LABELS=[]')"
# salida a archivo ($GITHUB_OUTPUT)
f=$(mktemp); GITHUB_OUTPUT=$f env -i PATH="$PATH" GITHUB_OUTPUT="$f" $AG 'LABELS=[]' bash "$SD/grouped-only.sh"; eq "GITHUB_OUTPUT recibe state" "state=failure" "$(head -1 "$f")"; rm -f "$f"
echo "grouped-only: $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
