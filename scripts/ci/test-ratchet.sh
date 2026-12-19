#!/usr/bin/env bash
# Pruebas de scripts/ci/ratchet.sh con fixtures generados (rojo/verde). Sin red ni GitHub. EXIT 0 = todo verde. Requiere bash, jq.
set -uo pipefail
cd "$(dirname "$0")/../.."
R=scripts/ci/ratchet.sh
export RATCHET_ARCH=x86_64   # D-14: los counts llevan la arquitectura; las pruebas de siempre son x86_64 aunque corran en un Mac arm64
fail=0
ok() { echo "ok   - $1"; }
ko() { echo "FAIL - $1"; fail=1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/ratchet.XXXXXX"); trap 'rm -rf "$T"' EXIT

# --- fixtures -------------------------------------------------------------------------------------------------------------
mklog() { # <fichero> <partición> <crate pasan fallan>...
  local f=$1 part=$2; shift 2
  { echo "partición $part: 40 tandas"; echo "== recuento por crate"
    while [ $# -ge 3 ]; do printf '%-18s pasan=%s fallan=%s sin_servicios=0 ignoradas=1\n' "$1" "$2" "$3"; shift 3; done
    echo "== ejecución de las tandas: 12 s (sin compilar)"; } > "$f"
}
mkrepo() { # <dir> <entradas de skip con motivo> <#ignore con motivo> [bare]
  local d=$1; mkdir -p "$d/ci" "$d/crates/a/src"
  { echo "# Motivo: deriva de escenario, reescritura pendiente"; local i; for ((i=1; i<=$2; i++)); do echo "prueba_omitida_$i"; done; } > "$d/ci/integration-skip.txt"
  printf '# Motivo: el runner no tiene cgroup delegado\nprueba_runner_env\n' > "$d/ci/runner-env-skip.txt"
  { local i; for ((i=1; i<=$3; i++)); do printf '#[test]\n#[ignore = "requires: servicio externo %s"]\nfn t%s() {}\n' "$i" "$i"; done
    [ "${4:-}" = bare ] && printf '#[test]\n#[ignore]\nfn sin_motivo() {}\n'; } > "$d/crates/a/src/lib.rs"
}
cat > "$T/ratchet.json" <<'J'
{ "shards": 2, "min_tests_executed": 100, "max_skipped": 5,
  "repos": { "os": { "max_skipped": 4 }, "gw": { "max_skipped": 1 } },
  "coverage": { "line_pct_baseline": null } }
J
mklog "$T/l1.log" 1/2 aios-core 40 0 aios-db 20 0
mklog "$T/l2.log" 2/2 aios-core 30 0 stos 10 0
bash $R counts "$T/l1.log" "$T/c1.json" >/dev/null 2>&1; bash $R counts "$T/l2.log" "$T/c2.json" >/dev/null 2>&1
mkrepo "$T/os" 2 1; mkdir -p "$T/gw/src"; printf '#[ignore = "requires: red externa"]\nfn g() {}\n' > "$T/gw/src/lib.rs"
chkr() { bash $R check --ratchet "$T/ratchet.json" --counts "$T/c1.json" --counts "$T/c2.json" --repo os="$T/os" --repo gw="$T/gw" "$@" 2>&1; }

# counts
jq -e '.executed == 60 and .pass == 60 and .fail == 0 and .shard == 1' "$T/c1.json" >/dev/null 2>&1 && ok "counts: executed/pass/fail/shard del log" || ko "counts: contenido de c1.json ($(cat "$T/c1.json" 2>&1))"
mklog "$T/lf.log" 1/2 aios-core 38 3
bash $R counts "$T/lf.log" "$T/cf.json" >/dev/null 2>&1
jq -e '.executed == 41 and .fail == 3' "$T/cf.json" >/dev/null 2>&1 && ok "counts: los fallos cuentan como ejecutados" || ko "counts: fallos ejecutados"
echo "sin resumen" > "$T/empty.log"
bash $R counts "$T/empty.log" "$T/ce.json" >/dev/null 2>&1; jq -e '.executed == 0' "$T/ce.json" >/dev/null 2>&1 && ok "counts: log sin resumen -> executed 0 (no inventa)" || ko "counts: log sin resumen"

# verde: 100 ejecutadas = minimo exacto; skips os = 3 entradas (2+1) + 1 ignore = 4 <= 4; gw 1 <= 1; total 5 <= 5
out=$(chkr); rc=$?
[ "$rc" = 0 ] && ok "check: en el limite exacto -> rc 0" || ko "check: limite exacto (rc=$rc: $out)"

# repo sin ningun #[ignore] ni ficheros de skip (p. ej. standar-agents): cuenta 0, no aborta en silencio
mkdir -p "$T/ag/src"; echo 'fn a() {}' > "$T/ag/src/lib.rs"
jq '.repos.ag = {"max_skipped": 0}' "$T/ratchet.json" > "$T/r2.json"
out=$(bash $R check --ratchet "$T/r2.json" --counts "$T/c1.json" --counts "$T/c2.json" --repo os="$T/os" --repo gw="$T/gw" --repo ag="$T/ag" 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q 'ag=0' && ok "check: repo sin skips ni ignores -> 0 (grep sin coincidencias no aborta)" || ko "check: repo sin skips (rc=$rc: $out)"

# rojo: tests ejecutados bajan del minimo
mklog "$T/l2.log" 2/2 aios-core 29 0 stos 10 0; bash $R counts "$T/l2.log" "$T/c2.json" >/dev/null 2>&1
out=$(chkr); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*min_tests_executed' && ok "check: ejecutados bajo el minimo -> rc 1 con ::error" || ko "check: bajo el minimo (rc=$rc: $out)"
out=$(chkr --partial); rc=$?
[ "$rc" = 0 ] && ok "check --partial: no exige el minimo (ejecucion parcial)" || ko "check --partial (rc=$rc: $out)"
mklog "$T/l2.log" 2/2 aios-core 30 0 stos 10 0; bash $R counts "$T/l2.log" "$T/c2.json" >/dev/null 2>&1

# shards invalidos: id 0 (log sin particion), fuera de rango, duplicados (un shard contado dos veces no puede hacer pasar el minimo)
cp "$T/c2.json" "$T/c2.good"
for case in 0 3 9; do
  jq --argjson s "$case" '.shard = $s' "$T/c2.good" > "$T/c2.json"
  out=$(chkr); rc=$?
  [ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*shard' && ok "check: shard id $case invalido (esperado 1..2) -> rc 1" || ko "check: shard id $case (rc=$rc: $out)"
done
jq '.shard = 1' "$T/c2.good" > "$T/c2.json"
out=$(chkr); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q 'duplicad' && ok "check: shard duplicado (1 y 1) -> rc 1" || ko "check: shard duplicado (rc=$rc: $out)"
out=$(chkr --partial); rc=$?
[ "$rc" = 1 ] && ok "check --partial: tambien rechaza shards duplicados/invalidos" || ko "check --partial duplicados (rc=$rc: $out)"
echo '{"shard":2,"executed":"x"}' > "$T/c2.json"
out=$(chkr); [ $? = 1 ] && ok "check: counts mal formado -> rc 1" || ko "check: counts mal formado"
cp "$T/c2.good" "$T/c2.json"

# rojo: faltan shards
out=$(bash $R check --ratchet "$T/ratchet.json" --counts "$T/c1.json" --repo os="$T/os" --repo gw="$T/gw" 2>&1); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*shards' && ok "check: falta el counts de un shard -> rc 1" || ko "check: falta un shard (rc=$rc: $out)"

# rojo: sube el numero de skips (una entrada mas en integration-skip.txt)
echo "prueba_nueva_omitida" >> "$T/os/ci/integration-skip.txt"
out=$(chkr); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*max_skipped' && ok "check: skips por encima del maximo del repo -> rc 1" || ko "check: skips suben (rc=$rc: $out)"
mkrepo "$T/os" 2 1

# rojo: un #[ignore] mas (mismo efecto)
printf '#[ignore = "requires: otra cosa"]\nfn extra() {}\n' >> "$T/os/crates/a/src/lib.rs"
out=$(chkr); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q 'max_skipped' && ok "check: un #[ignore] nuevo cuenta como skip -> rc 1" || ko "check: ignore nuevo (rc=$rc: $out)"
mkrepo "$T/os" 2 1

# rojo: skip sin motivo (entrada sin comentario previo)
printf '\nsin_motivo_alguno\n' >> "$T/os/ci/integration-skip.txt"
sed -i.bak 's/"os": { "max_skipped": 4 }/"os": { "max_skipped": 9 }/; s/"max_skipped": 5,/"max_skipped": 9,/' "$T/ratchet.json"
out=$(chkr); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*sin motivo' && echo "$out" | grep -q 'sin_motivo_alguno' && ok "check: entrada de skip sin motivo -> rc 1 y la nombra" || ko "check: skip sin motivo (rc=$rc: $out)"
mkrepo "$T/os" 2 1 bare
out=$(chkr); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q 'sin motivo' && ok "check: #[ignore] sin motivo -> rc 1" || ko "check: ignore sin motivo (rc=$rc: $out)"
mkrepo "$T/os" 2 1

# verde con holgura: sugiere endurecer (no cambia el fichero sin --update)
cp "$T/ratchet.json" "$T/ratchet.before"
out=$(chkr); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q 'baja max_skipped' && cmp -s "$T/ratchet.json" "$T/ratchet.before" && ok "check: holgura -> sugiere bajar el maximo sin tocar el fichero" || ko "check: holgura (rc=$rc: $out)"
out=$(chkr --update); rc=$?
jq -e '.max_skipped == 5 and .repos.os.max_skipped == 4 and .repos.gw.max_skipped == 1 and .min_tests_executed == 100' "$T/ratchet.json" >/dev/null 2>&1 && ok "check --update: baja los maximos a lo medido" || ko "check --update ($(jq -c . "$T/ratchet.json"))"
mklog "$T/l1.log" 1/2 aios-core 90 0 aios-db 20 0; bash $R counts "$T/l1.log" "$T/c1.json" >/dev/null 2>&1
out=$(chkr --update); jq -e '.min_tests_executed == 150' "$T/ratchet.json" >/dev/null 2>&1 && ok "check --update: sube el minimo a lo medido" || ko "check --update minimo ($(jq -c . "$T/ratchet.json"))"
# --update nunca empeora
mklog "$T/l1.log" 1/2 aios-core 10 0; bash $R counts "$T/l1.log" "$T/c1.json" >/dev/null 2>&1
chkr --update >/dev/null; jq -e '.min_tests_executed == 150' "$T/ratchet.json" >/dev/null 2>&1 && ok "check --update: no baja el minimo aunque se ejecute menos" || ko "check --update empeora"

# ratchet.json invalido
echo '{"min_tests_executed": "x"}' > "$T/bad.json"
bash $R check --ratchet "$T/bad.json" --counts "$T/c1.json" >/dev/null 2>&1; [ $? -ne 0 ] && ok "check: ratchet.json invalido -> rc != 0" || ko "check: ratchet invalido"
# el ratchet.json versionado es valido
jq -e '(.min_tests_executed|type=="number") and (.max_skipped|type=="number") and (.repos|type=="object")' ci/ratchet.json >/dev/null 2>&1 && ok "ci/ratchet.json versionado: esquema valido" || ko "ci/ratchet.json versionado: esquema"

# --- ids de shard: matriz de 8 (1..8) y la antigua de 6 (1..6, o 0..5 con ids mal numerados) ---------------------------------
# counts sinteticos {shard, pass, fail, executed}; repos con holgura para aislar el chequeo de shards.
cnt() { printf '{"shard":%s,"pass":1,"fail":0,"executed":1}\n' "$1" > "$T/k$1-$2.json"; }   # cnt <id> <tag>
cat > "$T/r8.json" <<'J'
{ "shards": 8, "min_tests_executed": 8, "max_skipped": 18, "repos": { "os": { "max_skipped": 9 }, "gw": { "max_skipped": 9 } } }
J
cat > "$T/r6.json" <<'J'
{ "shards": 6, "min_tests_executed": 6, "max_skipped": 18, "repos": { "os": { "max_skipped": 9 }, "gw": { "max_skipped": 9 } } }
J
rm -f "$T"/k*.json; for s in 1 2 3 4 5 6 7 8; do cnt $s a; done
ck() { local r=$1; shift; bash $R check --ratchet "$r" --repo os="$T/os" --repo gw="$T/gw" "$@" 2>&1; }
args8=(); for s in 1 2 3 4 5 6 7 8; do args8+=(--counts "$T/k$s-a.json"); done
out=$(ck "$T/r8.json" "${args8[@]}"); rc=$?
[ "$rc" = 0 ] && ok "shards 8: ids 1..8 completos -> rc 0" || ko "shards 8 completos (rc=$rc: $out)"

out=$(ck "$T/r8.json" "${args8[@]:0:14}"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*shards' && ok "shards 8: falta el shard 8 (solo 1..7) -> rc 1" || ko "shards 8 falta 8 (rc=$rc: $out)"

cnt 0 z; out=$(ck "$T/r8.json" --counts "$T/k0-z.json" "${args8[@]:2:14}"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*shard' && ok "shards 8: id 0 -> rc 1" || ko "shards 8 id 0 (rc=$rc: $out)"

cnt 9 z; out=$(ck "$T/r8.json" --counts "$T/k9-z.json" "${args8[@]:0:14}"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*shard' && ok "shards 8: id 9 fuera de la matriz -> rc 1" || ko "shards 8 id 9 (rc=$rc: $out)"

out=$(ck "$T/r8.json" "${args8[@]}" --counts "$T/k7-a.json"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q 'duplicad' && ok "shards 8: shard 7 informado dos veces -> rc 1" || ko "shards 8 duplicado (rc=$rc: $out)"

cp "$T/k2-a.json" "$T/k2-frac.json"; printf '{"shard":2.5,"pass":1,"fail":0,"executed":1}\n' > "$T/k2-frac.json"
frac=(); for s in 1 3 4 5 6 7 8; do frac+=(--counts "$T/k$s-a.json"); done; frac+=(--counts "$T/k2-frac.json")
out=$(ck "$T/r8.json" "${frac[@]}"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error.*shard' && ok "shards 8: id no entero (2.5) -> rc 1" || ko "shards 8 id fraccionario aceptado (rc=$rc: $out)"

printf '{"shard":3,"pass":1,"fail":0,"executed":-1}\n' > "$T/k3-neg.json"
neg=(); for s in 1 2 4 5 6 7 8; do neg+=(--counts "$T/k$s-a.json"); done; neg+=(--counts "$T/k3-neg.json")
out=$(ck "$T/r8.json" "${neg[@]}"); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error' && ok "shards 8: executed negativo -> rc 1" || ko "shards 8 executed negativo aceptado (rc=$rc: $out)"

out=$(ck "$T/r8.json" --partial "${args8[@]:0:10}"); rc=$?
[ "$rc" = 0 ] && ok "shards 8 --partial: ids 1..5 (ejecucion parcial) -> rc 0" || ko "shards 8 --partial 1..5 (rc=$rc: $out)"
cnt 9 z; out=$(ck "$T/r8.json" --partial --counts "$T/k9-z.json" "${args8[@]:0:10}"); rc=$?
[ "$rc" = 1 ] && ok "shards 8 --partial: id 9 -> rc 1" || ko "shards 8 --partial id 9 (rc=$rc: $out)"

# matriz antigua de 6 shards: ids 0..5 son invalidos (la numeracion es 1..6); 1..6 completos -> rc 0
rm -f "$T"/k*.json; for s in 0 1 2 3 4 5; do cnt $s a; done
old0=(); for s in 0 1 2 3 4 5; do old0+=(--counts "$T/k$s-a.json"); done
out=$(ck "$T/r6.json" "${old0[@]}"); rc=$?
[ "$rc" = 1 ] && ok "shards 6: ids 0..5 (base 0) -> rc 1" || ko "shards 6 ids 0..5 aceptados (rc=$rc: $out)"
rm -f "$T"/k*.json; for s in 1 2 3 4 5 6; do cnt $s a; done
old1=(); for s in 1 2 3 4 5 6; do old1+=(--counts "$T/k$s-a.json"); done
out=$(ck "$T/r6.json" "${old1[@]}"); rc=$?
[ "$rc" = 0 ] && ok "shards 6: ids 1..6 completos -> rc 0" || ko "shards 6 ids 1..6 (rc=$rc: $out)"

# el ratchet.json versionado (8 shards) acepta exactamente 1..8 y no mas
jq -e '.shards == 8' ci/ratchet.json >/dev/null 2>&1 && ok "ci/ratchet.json: shards = 8" || ko "ci/ratchet.json: shards != 8"
# --- D-14: mínimo por arquitectura (counts con `arch`) ---------------------------------------------------------------------
mkc() { # <arch> <salida> <shard> <pasan>   (log propio: no depende de las pruebas anteriores)
  mklog "$T/mk.log" "$3/2" aios-core "$4" 0; RATCHET_ARCH=$1 bash $R counts "$T/mk.log" "$2" >/dev/null 2>&1; }
mkc aarch64 "$T/ca1.json" 1 60; mkc aarch64 "$T/ca2.json" 2 40; mkc aarch64 "$T/ca2b.json" 2 39   # 100 y 99 ejecutadas en arm
mkc x86_64 "$T/cx1.json" 1 60
jq '.min_tests_executed = 100 | del(.min_tests_executed_by_arch)' "$T/ratchet.json" > "$T/rbase.json"
chka() { bash $R check --ratchet "$1" --counts "$T/ca1.json" --counts "$2" --repo os="$T/os" --repo gw="$T/gw" "${@:3}" 2>&1; }
out=$(chka "$T/rbase.json" "$T/ca2.json"); rc=$?; [ "$rc" = 0 ] && ok "arm: 100 ejecutadas, sin mínimo por arquitectura -> usa el de x86_64, rc 0" || ko "arm igual al mínimo (rc=$rc: $out)"
out=$(chka "$T/rbase.json" "$T/ca2b.json"); rc=$?; [ "$rc" = 1 ] && echo "$out" | grep -q "aviso: sin min_tests_executed_by_arch.aarch64" && ok "arm: 99 sin mínimo por arquitectura -> rc 1 (como hoy) con aviso" || ko "arm 99 sin by_arch (rc=$rc: $out)"
jq '.min_tests_executed_by_arch = {"aarch64": 99}' "$T/rbase.json" > "$T/rarch.json"
out=$(chka "$T/rarch.json" "$T/ca2b.json"); rc=$?; [ "$rc" = 0 ] && ok "arm: 99 con min_tests_executed_by_arch.aarch64=99 -> rc 0" || ko "arm 99 con by_arch (rc=$rc: $out)"
bash $R check --ratchet "$T/rarch.json" --counts "$T/cx1.json" --counts "$T/ca2b.json" --repo os="$T/os" --repo gw="$T/gw" >"$T/o.txt" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q "arquitecturas mezcladas" "$T/o.txt" && ok "counts x86_64 + aarch64 mezclados -> rc 1" || ko "mezcla de arquitecturas (rc=$rc)"
cp "$T/rarch.json" "$T/rup.json"; mkc aarch64 "$T/ca2c.json" 2 50   # 110 en arm
chka "$T/rup.json" "$T/ca2c.json" --update >/dev/null
jq -e '.min_tests_executed == 100 and .min_tests_executed_by_arch.aarch64 == 110' "$T/rup.json" >/dev/null 2>&1 && ok "--update en arm solo endurece min_tests_executed_by_arch (no toca el de x86_64)" || ko "--update arm ($(tr -d '\n ' < "$T/rup.json"))"
cp "$T/rbase.json" "$T/rup2.json"; chka "$T/rup2.json" "$T/ca2c.json" --update >/dev/null
jq -e '.min_tests_executed == 100 and (.min_tests_executed_by_arch|not)' "$T/rup2.json" >/dev/null 2>&1 && ok "--update en arm sin mínimo por arquitectura: no toca nada (no inventa uno)" || ko "--update arm sin by_arch"
mkc x86_64 "$T/cz.json" 1 60; jq -e '.arch=="x86_64"' "$T/cz.json" >/dev/null && ok "counts: incluye arch" || ko "counts sin arch"
mkc arm64 "$T/cy.json" 1 60; [ "$(jq -r .arch "$T/cy.json")" = aarch64 ] && ok "counts: RATCHET_ARCH=arm64 -> aarch64" || ko "counts arch arm64"
jq 'del(.arch)' "$T/cx1.json" > "$T/cold.json"; out=$(bash $R check --ratchet "$T/rbase.json" --counts "$T/cold.json" --counts "$T/ca2.json" --repo os="$T/os" --repo gw="$T/gw" 2>&1); [ $? = 1 ] && grep -q mezcladas <<<"$out" && ok "counts sin arch = x86_64 (mezclado con aarch64 -> rc 1)" || ko "counts antiguos sin arch"
exit $fail
