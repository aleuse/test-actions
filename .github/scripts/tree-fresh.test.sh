#!/usr/bin/env bash
# Pruebas de tree-fresh.sh (D-06 plan B). `gh` se sustituye por un doble que sirve JSON de un directorio y registra las llamadas (su contrato real lo prueba el sandbox).
# Idéntico en api/os/front. Uso: bash .github/scripts/tree-fresh.test.sh
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd); PASS=0; FAIL=0
eq() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: esperado='$2' real='$3'"; fi; }
T=$(mktemp -d "${TMPDIR:-/tmp}/tree-fresh-test.XXXXXX"); trap 'rm -rf "$T"' EXIT
dec() { env -i PATH="$PATH" "$@" bash "$SD/tree-fresh.sh" decide | sed 's/^[a-z]*=//' | tr '\n' ' ' | sed 's/ $//'; }
chk() { local n=$1 e=$2; shift 2; eq "$n" "$e" "$(dec "$@")"; }
AG=HEAD_REF=agent/x
chk "humano: no aplica"                     "success no aplica: la rama no es agent/* none"  HEAD_REF=andres/x MERGEABLE=true TESTED_TREE=a CURRENT_TREE=b
chk "borrador: no aplica"                   "success borrador: no aplica none"               $AG DRAFT=true MERGEABLE=true TESTED_TREE=a CURRENT_TREE=b
chk "arbol igual: verde"                    "success arbol del merge = arbol probado: no hace falta actualizar la rama none" $AG MERGEABLE=true TESTED_TREE=a CURRENT_TREE=a
chk "arbol distinto: rojo, actualizar"      "failure la base cambio y el arbol del merge difiere del probado: actualiza la rama (merge de la base) para probar el arbol real update-branch" $AG MERGEABLE=true TESTED_TREE=a CURRENT_TREE=b
chk "conflicto: rojo"                       "failure conflicto con la base: resuelve el conflicto (un push) y se vuelve a calcular resolve-conflict" $AG MERGEABLE=false TESTED_TREE=a CURRENT_TREE=a
chk "mergeable null: pendiente"             "pending GitHub aun calcula si el PR se puede fusionar wait" $AG MERGEABLE=null TESTED_TREE=a CURRENT_TREE=a
chk "mergeable vacio: pendiente"            "pending GitHub aun calcula si el PR se puede fusionar wait" $AG TESTED_TREE=a CURRENT_TREE=a
chk "sin tested-tree: delega en ci-gate"    "success sin tested-tree: no hay arbol que comparar; el CI del head (ci-gate) decide run-ci" $AG MERGEABLE=true CURRENT_TREE=b
chk "tested-tree con espacio final: se normaliza (no falso rojo)" "success arbol del merge = arbol probado: no hace falta actualizar la rama none" $AG MERGEABLE=true "TESTED_TREE=a " CURRENT_TREE=a
chk "Agent/ (mayusculas) aplica: arbol distinto => rojo" "failure la base cambio y el arbol del merge difiere del probado: actualiza la rama (merge de la base) para probar el arbol real update-branch" HEAD_REF=Agent/x MERGEABLE=true TESTED_TREE=a CURRENT_TREE=b
chk "sin merge sha: pendiente"              "pending sin merge_commit_sha todavia wait"      $AG MERGEABLE=true TESTED_TREE=a
# --- publish/sweep con gh doble ---
mkdir -p "$T/bin" "$T/api"; : >"$T/calls"
cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
# doble: sirve $FAKE/<ruta con / -> _ y sin ?query>.json (se aplica --jq con jq); registra POST
a="$*"; echo "gh $a" >>"$FAKE/calls"
[ "$1" = api ] || exit 9; shift; [ "$1" = --paginate ] && shift
if [ "$1" = -X ]; then echo "POST $*" >>"$FAKE/posts"; exit 0; fi
path=${1%%\?*}; shift; jq_f=""; while [ $# -gt 0 ]; do [ "$1" = --jq ] && jq_f=$2; shift; done
f="$FAKE/$(echo "$path" | tr '/' '_').json"; [ -f "$f" ] || { echo "sin doble para $path" >&2; exit 1; }
if [ -n "$jq_f" ]; then jq -r "$jq_f" "$f"; else cat "$f"; fi
GH
chmod +x "$T/bin/gh"
R=o/r
put() { printf '%s' "$2" >"$T/api/$(echo "$1" | tr '/' '_').json"; }
put repos/$R/pulls/7  '{"head":{"ref":"agent/a","sha":"H7"},"draft":false,"mergeable":true,"merge_commit_sha":"M7"}'
put repos/$R/pulls/8  '{"head":{"ref":"agent/b","sha":"H8"},"draft":false,"mergeable":true,"merge_commit_sha":"M8"}'
put repos/$R/pulls/9  '{"head":{"ref":"andres/c","sha":"H9"},"draft":false,"mergeable":true,"merge_commit_sha":"M9"}'
put repos/$R/pulls/13 '{"head":{"ref":"agent/g","sha":"H13"},"draft":true,"mergeable":true,"merge_commit_sha":"M13"}'
put repos/$R/pulls/10 '{"head":{"ref":"agent/d","sha":"H10"},"draft":false,"mergeable":null,"merge_commit_sha":null}'
put repos/$R/pulls/11 '{"head":{"ref":"agent/e","sha":"H11"},"draft":false,"mergeable":true,"merge_commit_sha":"M11"}'
put repos/$R/pulls/12 '{"head":{"ref":"agent/f","sha":"H12"},"draft":false,"mergeable":true,"merge_commit_sha":"M12"}'
put repos/$R/git/commits/M11 '{"tree":{"sha":"TREE_NOW_11"}}'
put repos/$R/git/commits/M12 '{"tree":{"sha":"TREE_NOW_12"}}'
# el mas reciente (primero) es un tested-tree PENDING; el valido es el success de debajo: el filtro debe ignorar el pending
put repos/$R/commits/H11/statuses '[{"context":"tested-tree","state":"pending","description":"TREE_PENDING"},{"context":"tested-tree","state":"success","description":"TREE_NOW_11"}]'
# solo pending/failure: no hay arbol probado valido => delega en ci-gate (success run-ci), nunca compara contra un arbol no probado
put repos/$R/commits/H12/statuses '[{"context":"tested-tree","state":"pending","description":"TREE_PENDING"},{"context":"tested-tree","state":"failure","description":"TREE_FAIL"}]'
put repos/$R/git/commits/M7 '{"tree":{"sha":"TREE_NOW_7"}}'
put repos/$R/git/commits/M8 '{"tree":{"sha":"TREE_NOW_8"}}'
put repos/$R/commits/H7/statuses  '[{"context":"tested-tree","state":"success","description":"TREE_NOW_7"}]'
put repos/$R/commits/H8/statuses  '[{"context":"tested-tree","state":"success","description":"TREE_OLD_8"},{"context":"ci","state":"success","description":"x"}]'
put repos/$R/commits/H10/statuses '[]'
export FAKE=$T; mv "$T/api"/* "$T/" ; 
pub() { : >"$T/posts"; PATH="$T/bin:$PATH" TREE_FRESH_TRIES=2 TREE_FRESH_SLEEP=0 bash "$SD/tree-fresh.sh" publish $R "$1" | tail -1; }
eq "publish: arbol igual"       "PR #7 H7 tree-fresh=success action=none"          "$(pub 7)"
eq "publish: POST statuses"     "POST -X POST repos/$R/statuses/H7 -f state=success -f context=tree-fresh -f description=arbol del merge = arbol probado: no hace falta actualizar la rama" "$(cat "$T/posts")"
eq "publish: arbol distinto"    "PR #8 H8 tree-fresh=failure action=update-branch" "$(pub 8)"
eq "publish: humano"            "PR #9 H9 tree-fresh=success action=none"          "$(pub 9)"
eq "publish: tested-tree pending se ignora, usa el success" "PR #11 H11 tree-fresh=success action=none" "$(pub 11)"
eq "publish: solo tested-tree pending/failure: delega en ci-gate" "PR #12 H12 tree-fresh=success action=run-ci" "$(pub 12)"
eq "publish: mergeable null"    "PR #10 H10 tree-fresh=pending action=wait"        "$(pub 10)"
put repos/$R/pulls '[{"number":7,"head":{"ref":"agent/a","sha":"H7"},"draft":false},{"number":8,"head":{"ref":"agent/b","sha":"H8"},"draft":false},{"number":9,"head":{"ref":"andres/c","sha":"H9"},"draft":false},{"number":13,"head":{"ref":"agent/g","sha":"H13"},"draft":true}]'
mv "$T/api/"* "$T/" 2>/dev/null; : >"$T/posts"
SW=$(PATH="$T/bin:$PATH" TREE_FRESH_TRIES=1 bash "$SD/tree-fresh.sh" sweep $R develop | tr '\n' '|' | sed 's/|$//')
eq "sweep: publica cada PR abierto" "PR #7 H7 tree-fresh=success action=none|PR #8 H8 tree-fresh=failure action=update-branch|PR #9 H9 tree-fresh=success action=none|PR #13 H13 tree-fresh=success action=none" "$SW"
# la base se movio: antes de evaluar, todo agent/* no-borrador pasa a pending (si el sweep se corta por tiempo no queda un success viejo = falso verde)
eq "sweep: primero pending a los agent/* no borrador (7 y 8), luego los finales" "pending pending success failure success success" "$(sed -n 's/.*-f state=\([a-z]*\).*/\1/p' "$T/posts" | tr '\n' ' ' | sed 's/ $//')"
eq "sweep: 2 pending + 4 finales publicados" "6" "$(wc -l <"$T/posts" | tr -d ' ')"
echo "tree-fresh: $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
