#!/usr/bin/env bash
# Prueba de arm-paired-report.py con corridas sintéticas (sin red). EXIT 0 = todo verde. Requiere python3.
set -uo pipefail
cd "$(dirname "$0")"; R=./arm-paired-report.py
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FAIL=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; FAIL=1; }
gen() { # <salida> <k_x64> <k_arm> <ratio> <arm_conclusion_shard2> <flaky_rep|0> <sha_arm> <label_arm>
python3 - "$@" <<'PY'
import json,sys
out,kx,ka,ratio,c2,flaky,sha_arm,lab=sys.argv[1],int(sys.argv[2]),int(sys.argv[3]),float(sys.argv[4]),sys.argv[5],int(sys.argv[6]),sys.argv[7],sys.argv[8]
def job(name,secs,concl,labels):
    return {"name":name,"conclusion":concl,"started_at":"2026-12-18T10:00:00Z","completed_at":"2026-12-18T%02d:%02d:%02dZ"%(10+int(secs)//3600,(int(secs)%3600)//60,int(secs)%60),"labels":labels}
runs=[]
for rep in range(1,kx+1):
    runs.append({"run_id":rep,"arch":"x64","rep":rep,"head_sha":"a"*40,"jobs":[job("RSpec shard 1",600,"success",["ubuntu-24.04"]),job("RSpec shard 2",660,"success",["ubuntu-24.04"]),job("plan",30,"success",["ubuntu-24.04"])]})
for rep in range(1,ka+1):
    c=c2
    if flaky==rep: c="failure"
    runs.append({"run_id":100+rep,"arch":"arm64","rep":rep,"head_sha":sha_arm*40,"jobs":[job("RSpec shard 1",600*ratio,"success",[lab]),job("RSpec shard 2",660*ratio,c,[lab]),job("plan",30,"success",["ubuntu-24.04"])]})
json.dump(runs,open(out,"w"))
PY
}
chk() { # <nombre> <rc esperado> <texto esperado> -- args de gen
  local name=$1 rc=$2 txt=$3; shift 3; gen "$T/r.json" "$@"; out=$($R --runs "$T/r.json" 2>&1); got=$?
  if [ "$got" = "$rc" ] && grep -q -- "$txt" <<<"$out"; then ok "$name"; else ko "$name (rc=$got esperado $rc; busca '$txt')"; echo "$out" | head -20; fi; }
chk "10+10, 1,10x, todo verde, misma SHA => CUMPLE" 0 "CUMPLE" 10 10 1.10 success 0 a ubuntu-24.04-arm
chk "1,50x => NO CUMPLE por duración" 1 "1.50x" 10 10 1.50 success 0 a ubuntu-24.04-arm
chk "shard 2 rojo en TODAS las corridas arm => NO CUMPLE (diferencia de veredicto)" 1 "DIFERENCIA" 10 10 1.0 failure 0 a ubuntu-24.04-arm
chk "K=9 => INDETERMINADO" 3 "K=10" 9 9 1.0 success 0 a ubuntu-24.04-arm
chk "un rojo aislado en arm (1 de 10) => inestable/INDETERMINADO, no atribuido" 3 "inestable" 10 10 1.0 success 4 a ubuntu-24.04-arm
chk "SHA distinto => INDETERMINADO" 3 "mismo SHA" 10 10 1.0 success 0 b ubuntu-24.04-arm
chk "arm sin etiqueta arm (el selector no aplicó) => INDETERMINADO" 3 "ningún job se movió" 10 10 1.0 success 0 a ubuntu-24.04
chk "arm con menos corridas por job (K distintos) => AUSENTE cuenta como diferencia" 1 "AUSENTE" 10 9 1.0 success 0 a ubuntu-24.04-arm
# --ignore y --json
gen "$T/r.json" 10 10 1.0 success 0 a ubuntu-24.04-arm; $R --runs "$T/r.json" --ignore plan --json "$T/o.json" >/dev/null; python3 -c "import json;d=json.load(open('$T/o.json'));assert d['status']=='CUMPLE' and all(r[0]!='plan' for r in d['rows'])" && ok "--ignore y --json" || ko "--ignore y --json"
exit $FAIL
