#!/usr/bin/env bash
# Pruebas de integrator-quota.sh (D-04). Sin red. Idéntico en api/os/front. Uso: bash .github/scripts/integrator-quota.test.sh
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd); PASS=0; FAIL=0
eq() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: esperado='$2' real='$3'"; fi; }
# res <env...> -> "integrator used verdict action reason" en una linea
res() { env -i PATH="$PATH" "$@" bash "$SD/integrator-quota.sh" | awk -F= '$1!="quota"{printf "%s ", $2}' | sed 's/ $//'; }
chk() { local n=$1 e=$2; shift 2; eq "$n" "$e" "$(res "$@")"; }
NOW=NOW=2026-12-18T12:00:00Z
INT='LABELS=["integrator"]'
r() { printf '{"id":%s,"created_at":"%s","status":"%s","conclusion":%s,"head_sha":"%s"}' "$1" "$2" "$3" "$4" "$5"; }
OK1=$(r 1 2026-12-18T01:00:00Z completed '"success"' aaa); OK2=$(r 2 2026-12-18T05:00:00Z completed '"failure"' bbb)
OLD=$(r 3 2026-12-17T10:00:00Z completed '"success"' ooo)      # fuera de ventana (26 h)
CAN=$(r 4 2026-12-18T06:00:00Z completed '"cancelled"' ccc)    # cancelada: no cuenta
SKP=$(r 5 2026-12-18T06:30:00Z completed '"skipped"' ddd)
CUR=$(r 6 2026-12-18T11:59:00Z in_progress null eee)           # candidata (head eee)
RUN2="RUNS=[$OK1,$OK2,$CUR]"
# --- definicion de integrador ---
chk "no integrador: etiqueta ausente, pocos commits"   "false 0 allow none not-integrator"  $NOW 'LABELS=[]' COMMITS=3 CREATED_AT=2026-12-17T00:00:00Z ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "integrador por etiqueta"                          "true 2 block cancel quota-exceeded"  $NOW $INT ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "integrador por 21 commits"                        "true 2 block cancel quota-exceeded"  $NOW 'LABELS=[]' COMMITS=21 ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "20 commits no es integrador"                      "false 0 allow none not-integrator"   $NOW 'LABELS=[]' COMMITS=20 CREATED_AT=2026-12-17T00:00:00Z ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "integrador por 5 dias abierto"                    "true 2 block cancel quota-exceeded"  $NOW 'LABELS=[]' COMMITS=3 CREATED_AT=2026-12-13T12:00:00Z ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "4 dias abierto no es integrador"                  "false 0 allow none not-integrator"   $NOW 'LABELS=[]' COMMITS=3 CREATED_AT=2026-12-14T12:00:00Z ACTION=synchronize HEAD_SHA=eee "$RUN2"
# --- hallazgo 1 (sandbox tanda 3): toda rama agent/* queda limitada aunque L no etiquete `integrator` (falla cerrado); el prefijo no distingue mayusculas (como startsWith)
chk "agent/* sin etiqueta: integrador (limitada)"      "true 2 block cancel quota-exceeded"  $NOW 'LABELS=[]' COMMITS=3 CREATED_AT=2026-12-17T00:00:00Z HEAD_REF=agent/x ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "Agent/* (mayuscula) tambien se limita"            "true 2 block cancel quota-exceeded"  $NOW 'LABELS=[]' HEAD_REF=Agent/X ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "agent/* con cuota libre: permite"                 "true 1 allow none within-quota"      $NOW 'LABELS=[]' HEAD_REF=agent/x ACTION=synchronize HEAD_SHA=eee "RUNS=[$OK1,$CUR]"
chk "rama humana sin etiqueta: no se limita"           "false 0 allow none not-integrator"   $NOW 'LABELS=[]' COMMITS=3 CREATED_AT=2026-12-17T00:00:00Z HEAD_REF=feature/x ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "agents/x (otro prefijo) no es agent/*"            "false 0 allow none not-integrator"   $NOW 'LABELS=[]' COMMITS=3 CREATED_AT=2026-12-17T00:00:00Z HEAD_REF=agents/x ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "rama humana con etiqueta integrator: se limita"   "true 2 block cancel quota-exceeded"  $NOW $INT HEAD_REF=feature/x ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "HEAD_REF vacio y sin etiqueta: sigue como antes"  "false 0 allow none not-integrator"   $NOW 'LABELS=[]' HEAD_REF= COMMITS=3 CREATED_AT=2026-12-17T00:00:00Z ACTION=synchronize HEAD_SHA=eee "$RUN2"
# --- cuota ---
chk "0 corridas: permite"                              "true 0 allow none within-quota"      $NOW $INT ACTION=synchronize HEAD_SHA=eee 'RUNS=[]'
chk "1 corrida: permite"                               "true 1 allow none within-quota"      $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$OK1,$CUR]"
chk "2 corridas: la 3.ª se cancela"                    "true 2 block cancel quota-exceeded"  $NOW $INT ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "fuera de ventana no cuenta"                       "true 1 allow none within-quota"      $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$OLD,$OK1,$CUR]"
chk "canceladas y omitidas no cuentan"                 "true 1 allow none within-quota"      $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$CAN,$SKP,$OK1,$CUR]"
chk "en curso de otro head POSTERIOR a la candidata cuenta (conservador)" "true 2 block cancel quota-exceeded"  $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$OK1,$(r 7 2026-12-18T11:59:30Z in_progress null fff),$CUR]"
# B-1: rafaga de dos pushes (A y luego B): el concurrency de ci.yml cancela A, pero la API aun lo muestra en curso; no es un falso bloqueo
chk "B-1 rafaga: en curso de un head ANTERIOR no cuenta (lo cancela el concurrency)" "true 1 allow none within-quota" $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$OK1,$(r 7 2026-12-18T11:58:00Z in_progress null fff),$CUR]"
chk "B-1 rafaga: en cola (queued) anterior tampoco cuenta" "true 1 allow none within-quota" $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$OK1,$(r 7 2026-12-18T11:58:00Z queued null fff),$CUR]"
chk "B-1 rafaga con cuota realmente agotada sigue bloqueando" "true 2 block cancel quota-exceeded" $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$OK1,$OK2,$(r 7 2026-12-18T11:58:00Z in_progress null fff),$CUR]"
chk "sin candidata en RUNS (evento sin CI): el en curso ajeno cuenta" "true 2 block none quota-exceeded-no-run" $NOW 'LABELS=["integrator","foo"]' ACTION=labeled LABEL=foo HEAD_SHA=eee "RUNS=[$OK1,$(r 7 2026-12-18T11:58:00Z in_progress null fff)]"
chk "la candidata no se cuenta a si misma"             "true 0 allow none within-quota"      $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$CUR]"
chk "corrida completa del mismo head SI cuenta"        "true 2 block cancel quota-exceeded"  $NOW $INT ACTION=synchronize HEAD_SHA=aaa "RUNS=[$OK1,$OK2]"
chk "justo en el borde de 24 h no cuenta"              "true 0 allow none within-quota"      $NOW $INT ACTION=synchronize HEAD_SHA=eee "RUNS=[$(r 8 2026-12-17T12:00:00Z completed '"success"' g1),$(r 9 2026-12-17T11:59:59Z completed '"success"' g2),$CUR]"
chk "QUOTA=3 ajustable"                                "true 2 allow none within-quota"      $NOW $INT QUOTA=3 ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "RUNS invalido: bloquea cerrado"                   "true 0 block cancel runs-invalido"   $NOW $INT ACTION=synchronize HEAD_SHA=eee 'RUNS=basura'
# --- eventos que no arrancan CI ---
chk "labeled ajena con cuota agotada: nada que cancelar" "true 2 block none quota-exceeded-no-run" $NOW 'LABELS=["integrator","foo"]' ACTION=labeled LABEL=foo HEAD_SHA=eee "RUNS=[$OK1,$OK2]"
chk "ready_for_review con cuota agotada: cancela"      "true 2 block cancel quota-exceeded"  $NOW $INT ACTION=ready_for_review HEAD_SHA=eee "$RUN2"
# --- ci:force ---
F='LABELS=["integrator","ci:force"]'
chk "ci:force presente en push: consume"               "true 2 forced consume force-label-present" $NOW "$F" ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "labeled ci:force: relanza"                        "true 2 forced rerun force-label-reruns"    $NOW "$F" ACTION=labeled LABEL=ci:force HEAD_SHA=eee "RUNS=[$OK1,$OK2,$CAN]"
chk "ci:force sin cuota agotada: se retira (no queda como autorizacion latente)" "true 1 allow unlabel force-label-unneeded" $NOW "$F" ACTION=synchronize HEAD_SHA=eee "RUNS=[$OK1,$CUR]"
chk "ci:force sin cuota agotada y evento labeled: tambien se retira" "true 1 allow unlabel force-label-unneeded" $NOW "$F" ACTION=labeled LABEL=ci:force HEAD_SHA=eee "RUNS=[$OK1,$CUR]"
chk "labeled de OTRA etiqueta con ci:force presente: no consume"  "true 2 forced none force-label-kept" $NOW "$F" ACTION=labeled LABEL=foo HEAD_SHA=eee "RUNS=[$OK1,$OK2]"
EVF='[{"event":"labeled","label":"ci:force","actor":"lead","created_at":"2026-12-18T11:00:00Z"}]'
EVX='[{"event":"labeled","label":"ci:force","actor":"agente-bot","created_at":"2026-12-18T11:00:00Z"}]'
chk "ci:force de L verificado"                         "true 2 forced consume force-label-present" $NOW "$F" FORCE_LABELERS=lead "EVENTS=$EVF" ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "ci:force de un agente: no vale"                   "true 2 block cancel force-unauthorized"    $NOW "$F" FORCE_LABELERS=lead "EVENTS=$EVX" ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "ci:force sin eventos: no vale (cierra)"           "true 2 block cancel force-unauthorized"    $NOW "$F" FORCE_LABELERS=lead 'EVENTS=[]' ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "LIMITE identidad compartida: ci:force vale"       "true 2 forced consume force-label-present" $NOW "$F" FORCE_LABELERS=aleuse 'EVENTS=[{"event":"labeled","label":"ci:force","actor":"aleuse","created_at":"2026-12-18T11:00:00Z"}]' ACTION=synchronize HEAD_SHA=eee "$RUN2"
# hallazgo 4: FORCE_LABELERS sin distinguir mayusculas (GitHub no las distingue en logins), igual que GROUP_LABELERS
chk "FORCE_LABELERS en mayusculas, actor en minusculas" "true 2 forced consume force-label-present" $NOW "$F" FORCE_LABELERS=LEAD "EVENTS=$EVF" ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "FORCE_LABELERS en minusculas, actor en mayusculas" "true 2 forced consume force-label-present" $NOW "$F" FORCE_LABELERS=lead 'EVENTS=[{"event":"labeled","label":"ci:force","actor":"LeAd","created_at":"2026-12-18T11:00:00Z"}]' ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "FORCE_LABELERS con espacios y varios logins"       "true 2 forced consume force-label-present" $NOW "$F" 'FORCE_LABELERS=otro , Lead' "EVENTS=$EVF" ACTION=synchronize HEAD_SHA=eee "$RUN2"
chk "mayusculas no autorizan a otro login"              "true 2 block cancel force-unauthorized"    $NOW "$F" FORCE_LABELERS=LEAD "EVENTS=$EVX" ACTION=synchronize HEAD_SHA=eee "$RUN2"
# salida a archivo
f=$(mktemp); env -i PATH="$PATH" GITHUB_OUTPUT="$f" $NOW $INT ACTION=synchronize HEAD_SHA=eee "$RUN2" bash "$SD/integrator-quota.sh"; eq "GITHUB_OUTPUT: verdict" "verdict=block" "$(grep '^verdict=' "$f")"; rm -f "$f"
echo "integrator-quota: $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
