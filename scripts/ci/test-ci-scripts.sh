#!/usr/bin/env bash
# Pruebas de los scripts de CI (run-logged, ci-summary, clippy-ratchet si existe, job-summary). Sin red ni GitHub.
# Uso: bash scripts/ci/test-ci-scripts.sh   (EXIT 0 = todo verde). Requiere bash, jq.
set -uo pipefail
cd "$(dirname "$0")/../.."
fail=0
ok() { echo "ok   - $1"; }
ko() { echo "FAIL - $1"; fail=1; }
chk() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then ok "$msg"; else ko "$msg"; fi; }
T=$(mktemp -d "${TMPDIR:-/tmp}/cits.XXXXXX"); trap 'rm -rf "$T"' EXIT
export CI_LOG_DIR="$T/logs" GITHUB_STEP_SUMMARY="$T/summary.md"
R=scripts/ci/run-logged.sh S=scripts/ci/ci-summary.sh J=scripts/ci/job-summary.sh

# --- run-logged ---
chk "run-logged: existe y es ejecutable por bash" test -f $R
out=$(bash $R okcase "echo hola" -- bash -c 'printf "\033[32mverde\033[0m\n"' 2>&1); rc=$?
[ "$rc" = 0 ] && ok "run-logged: exito -> rc 0" || ko "run-logged: exito -> rc 0 (rc=$rc)"
echo "$out" | grep -q '^::group::okcase' && ok "run-logged: abre ::group::" || ko "run-logged: abre ::group::"
grep -q $'\033' "$T/logs/okcase.log" 2>/dev/null && ko "run-logged: el log no lleva ANSI" || { [ -f "$T/logs/okcase.log" ] && ok "run-logged: el log no lleva ANSI"; } || ko "run-logged: log inexistente"
out=$(bash $R failcase "cargo test -p x" -- bash -c 'echo "thread t panicked at crates/x/src/lib.rs:42:5:"; echo "test result: FAILED. 1 passed; 1 failed"; exit 101' 2>&1); rc=$?
[ "$rc" = 101 ] && ok "run-logged: propaga el rc del comando (101)" || ko "run-logged: propaga el rc (rc=$rc)"
echo "$out" | grep -q '^::error title=failcase' && ok "run-logged: ::error con titulo" || ko "run-logged: ::error con titulo"
echo "$out" | grep -q 'cargo test -p x' && ok "run-logged: el error incluye el comando para reproducir" || ko "run-logged: comando de reproduccion"
echo "$out" | grep -q '^::error file=crates/x/src/lib.rs,line=42' && ok "run-logged: ::error file=,line= desde 'panicked at'" || ko "run-logged: ::error file=,line="
grep -q 'failcase' "$GITHUB_STEP_SUMMARY" 2>/dev/null || [ -f "$T/logs/rows.md" ] && ok "run-logged: deja fila de resumen" || ko "run-logged: fila de resumen"
bash $R x1 2>/dev/null; [ $? -eq 2 ] && ok "run-logged: uso incorrecto -> rc 2" || ko "run-logged: uso incorrecto -> rc 2"

# --- ci-summary ---
chk "ci-summary: existe" test -f $S
NEEDS='{"lint":{"result":"success"},"test":{"result":"skipped"}}' bash $S >/dev/null 2>&1 && ok "ci-summary: success+skipped -> rc 0" || ko "ci-summary: success+skipped -> rc 0"
NEEDS='{"lint":{"result":"success"},"test":{"result":"failure"}}' bash $S >/dev/null 2>&1 && ko "ci-summary: failure -> rc 1" || ok "ci-summary: failure -> rc 1"
NEEDS='{"lint":{"result":"cancelled"}}' bash $S >/dev/null 2>&1 && ko "ci-summary: cancelled -> rc 1" || ok "ci-summary: cancelled -> rc 1"
bash $S >/dev/null 2>&1 && ko "ci-summary: sin NEEDS -> rc != 0" || ok "ci-summary: sin NEEDS -> rc != 0"
o=$(NEEDS='{"lint":{"result":"failure"}}' bash $S 2>&1); echo "$o" | grep -q "^::error.*lint" && ok "ci-summary: ::error nombra el job fallido" || ko "ci-summary: ::error nombra el job"

# --- job-summary ---
chk "job-summary: existe" test -f $J
: > "$GITHUB_STEP_SUMMARY"
JOB_NAME=demo JOB_STATUS=failure CACHE_HIT=false SUMMARY_INFO=$'gateway_sha=abc\nrust=1.99.1' bash $J >/dev/null 2>&1
grep -q 'demo' "$GITHUB_STEP_SUMMARY" && grep -q 'gateway_sha=abc' "$GITHUB_STEP_SUMMARY" && grep -qi 'miss' "$GITHUB_STEP_SUMMARY" && ok "job-summary: job, pines y cache miss" || ko "job-summary: job, pines y cache miss"
grep -qi 'siguiente paso' "$GITHUB_STEP_SUMMARY" && ok "job-summary: en fallo indica el siguiente paso" || ko "job-summary: siguiente paso en fallo"

# --- clippy-ratchet con salida coloreada (regresion del fallo mudo del run 44102759632) ---
mkdir -p "$T/bin"
cat > "$T/bin/cargo" <<'CG'
#!/usr/bin/env bash
printf 'crates/a/src/lib.rs:3:5: \033[33mwarning\033[0m: unused variable\n'
printf 'crates/a/src/lib.rs:9:1: \033[33mwarning\033[0m: other\n'
exit 0
CG
chmod +x "$T/bin/cargo"
echo 5 > "$T/base.txt"
out=$(PATH="$T/bin:$PATH" CLIPPY_BASELINE_FILE="$T/base.txt" bash scripts/ci/clippy-ratchet.sh 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q 'clippy: 2 avisos' && ok "clippy-ratchet: cuenta avisos con ANSI (2 <= tope 5)" || ko "clippy-ratchet: cuenta avisos con ANSI (rc=$rc: $out)"
echo 1 > "$T/base.txt"
out=$(PATH="$T/bin:$PATH" CLIPPY_BASELINE_FILE="$T/base.txt" bash scripts/ci/clippy-ratchet.sh 2>&1); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '::error' && ok "clippy-ratchet: sube el tope -> rc 1 con ::error" || ko "clippy-ratchet: sube el tope (rc=$rc)"
cat > "$T/bin/cargo" <<'CG'
#!/usr/bin/env bash
printf 'cargo: nada util\n'; exit 0
CG
echo 3 > "$T/base.txt"
out=$(PATH="$T/bin:$PATH" CLIPPY_BASELINE_FILE="$T/base.txt" bash scripts/ci/clippy-ratchet.sh 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q 'clippy: 0 avisos' && ok "clippy-ratchet: 0 avisos no falla en silencio (grep sin coincidencias)" || ko "clippy-ratchet: 0 avisos (rc=$rc: $out)"
# clippy-ratchet no cuenta avisos de crates hermanos (ruta absoluta: standar-ai-gateway fijado por pin) ni falla por ellos
cat > "$T/bin/cargo" <<'CG'
#!/usr/bin/env bash
printf 'crates/a/src/lib.rs:3:5: warning: propio\n'
printf '/srv/ci/x/standar-ai-gateway/src/lib.rs:216:65: warning: ajeno 1\n'
printf '/srv/ci/x/standar-ai-gateway/src/lib.rs:300:1: warning: ajeno 2\n'
exit 0
CG
echo 1 > "$T/base.txt"
out=$(PATH="$T/bin:$PATH" CLIPPY_BASELINE_FILE="$T/base.txt" bash scripts/ci/clippy-ratchet.sh 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q 'clippy: 1 avisos' && ok "clippy-ratchet: ignora avisos de repos hermanos (ruta absoluta)" || ko "clippy-ratchet: ignora hermanos (rc=$rc: $out)"
# free-disk: existe y no falla fuera de un runner (sin sudo/rutas)
chk "free-disk: script existe" test -f scripts/ci/free-disk.sh
FREE_DISK_DRY_RUN=1 bash scripts/ci/free-disk.sh >/dev/null 2>&1 && ok "free-disk: dry-run rc 0" || ko "free-disk: dry-run rc 0"
# reparto ponderado de shards (ci/tanda-weights.tsv): particion exacta
chk "partition: reparto ponderado exacto y determinista (scripts/dev/test-partition.sh)" bash scripts/dev/test-partition.sh
chk "partition: ci/tanda-weights.tsv con filas segundos<TAB>crate<TAB>prueba" bash -c "grep -vE '^(#|\$)' ci/tanda-weights.tsv | awk -F'\t' 'NF==3 && \$1+0>0 {n++} END{exit !(n>=40)}'"

chk "junit (O-01): lib-junit.sh convierte results.tsv a JUnit (scripts/dev/test-junit.sh)" bash scripts/dev/test-junit.sh

# --- fixture cd4 de las pruebas reales del lector PDF: la variable la exporta el paso "Dataproc venv" y apunta a un archivo del repo ---
chk "ci: AIOS_TEST_CD4_PDF exportada en ci.yml y fixture cd4-anexo.pdf versionado" bash -c 'grep -q "AIOS_TEST_CD4_PDF=.*tests/fixtures/cd4/cd4-anexo.pdf" .github/workflows/ci.yml && git ls-files --error-unmatch tests/fixtures/cd4/cd4-anexo.pdf >/dev/null 2>&1 || [ -f tests/fixtures/cd4/cd4-anexo.pdf ]'

# --- log-hygiene (ratchet de eprintln! no-test en aios-core y stos) ---
LH=scripts/ci/check-log-hygiene.sh
chk "log-hygiene: baseline real en verde" bash $LH
# Sumidero aios-obs: +1 justificado (emit_line en line.rs es el unico eprintln! no-test de aios-obs; ver cabecera de check-log-hygiene.sh).
chk "log-hygiene: sumidero aios-obs = 1 eprintln! (line.rs) y su entrada de baseline" bash -c 'n=$(grep -c "eprintln!(" crates/aios-obs/src/line.rs); [ "$n" = 1 ] && grep -q "^crates/aios-obs/src/line.rs 1$" scripts/ci/log-hygiene-baseline.txt'
mkdir -p "$T/lh/crates/aios-core/src" "$T/lh/crates/stos/src" "$T/lh/crates/stos/tests"
printf 'fn a(){ eprintln!("x"); }\n#[cfg(test)]\nmod tests {\n  fn t(){ eprintln!("t"); }\n}\n' > "$T/lh/crates/aios-core/src/a.rs"
printf 'fn b(){}\n#[cfg(test)]\nmod tests;\nfn c(){ eprintln!("{line}"); }\n#[cfg(test)]\neprintln!("solo test");\n' > "$T/lh/crates/stos/src/b.rs"
printf 'fn t(){ eprintln!("ignorado"); }\n' > "$T/lh/crates/stos/tests/t.rs"
git -C "$T/lh" init -q && git -C "$T/lh" add -A
printf 'crates/aios-core/src/a.rs 1\ncrates/stos/src/b.rs 1\n' > "$T/lh/base.txt"
lh() { LOG_HYGIENE_ROOT="$T/lh" LOG_HYGIENE_BASELINE="$T/lh/base.txt" bash $PWD/$LH "$@"; }
out=$(lh 2>&1); rc=$?
[ "$rc" = 0 ] && echo "$out" | grep -q 'log-hygiene: 2 eprintln!' && ok "log-hygiene: ignora tests, mod tests y lineas #[cfg(test)] (2 <= tope 2)" || ko "log-hygiene: conteo (rc=$rc: $out)"
printf 'fn d(){ eprintln!("{body}"); }\n' >> "$T/lh/crates/aios-core/src/a.rs"; git -C "$T/lh" add -A
out=$(lh 2>&1); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q '^::error title=log-hygiene::crates/aios-core/src/a.rs: 2' && echo "$out" | grep -q '{body}' && ok "log-hygiene: eprintln! nuevo -> rc 1, ::error y linea ofensora" || ko "log-hygiene: eprintln! nuevo (rc=$rc: $out)"
printf 'fn e(){ eprintln!("nuevo"); }\n' > "$T/lh/crates/stos/src/c.rs"; git -C "$T/lh" add -A
out=$(lh 2>&1); rc=$?
[ "$rc" = 1 ] && echo "$out" | grep -q 'c.rs: 1 eprintln! no-test (tope 0)' && ok "log-hygiene: archivo nuevo con eprintln! -> tope 0 -> rc 1" || ko "log-hygiene: archivo nuevo (rc=$rc: $out)"

# --- ratchet (tests ejecutados / skips / motivos) ---
bash scripts/ci/test-ratchet.sh >"$T/ratchet.out" 2>&1 && ok "ratchet: scripts/ci/test-ratchet.sh en verde" || { cat "$T/ratchet.out"; ko "ratchet: scripts/ci/test-ratchet.sh"; }
bash scripts/ci/test-ci-local-steps.sh >"$T/cls.out" 2>&1 && ok "ci-local-steps: scripts/ci/test-ci-local-steps.sh en verde (o SKIP visible)" || { cat "$T/cls.out"; ko "ci-local-steps"; }
bash scripts/ci/test-ci-local-lib.sh >"$T/cll.out" 2>&1 && ok "ci-local-lib: cleanup verificado, volumenes en uso, verificacion del tar" || { cat "$T/cll.out"; ko "ci-local-lib"; }
# el ratchet cuenta los shards de la matriz de test-integration: ci/ratchet.json "shards" no puede derivar del workflow
wf_shards=$(awk '/^  test-integration:/{f=1} f && /shard: \[/{gsub(/[^0-9,]/,""); n=split($0,a,","); print n; exit}' .github/workflows/ci.yml)
[ -n "$wf_shards" ] && [ "$(jq .shards ci/ratchet.json)" = "$wf_shards" ] && ok "ratchet: ci/ratchet.json shards == matriz de test-integration ($wf_shards)" || ko "ratchet: ci/ratchet.json shards ($(jq .shards ci/ratchet.json)) != matriz del workflow ($wf_shards)"
# --- check-rails-plan-contract (D3: re-pin a develop-avance tras el merge de Rails; --check-merged falla claro si el pin no esta mergeado) ---
RP=$T/rp; mkdir -p "$RP/os/scripts/ci" "$RP/os/contracts/rails/plans" "$RP/api/config/p"
cp scripts/ci/check-rails-plan-contract.sh "$RP/os/scripts/ci/"
(
  cd "$RP/api" && git init -q -b develop-avance . && git config user.email t@t && git config user.name t
  echo '{"v":1}' > config/p/s.json; git add -A; git commit -qm base
  git checkout -q -b feat; echo '{"v":2}' > config/p/s.json; git commit -qam bbox; git rev-parse HEAD > "$RP/feat.sha"
  git checkout -q develop-avance; git update-ref refs/remotes/origin/develop-avance develop-avance
  git update-ref refs/remotes/origin/feat feat
) >/dev/null 2>&1
printf 'RAILS_REPO=x/y\nRAILS_BRANCH=feat\nRAILS_SHA=%s\nRAILS_PATH=config/p/s.json\nSCHEMA_SHA256=%s\n' "$(cat "$RP/feat.sha")" "$(echo '{"v":2}' | shasum -a 256 | cut -d' ' -f1)" > "$RP/os/contracts/rails/plans/plan_extract.v1.schema.SOURCE"
echo '{"v":2}' > "$RP/os/contracts/rails/plans/plan_extract.v1.schema.json"
rp() { (cd "$RP/os" && STANDAR_API_REPO="$RP/api" RAILS_REF="${REF:-origin/develop-avance}" bash scripts/ci/check-rails-plan-contract.sh "$@"); }
o=$(rp --check-merged 2>&1); rc=$?
[ "$rc" = 1 ] && echo "$o" | grep -q 'NO esta en origin/develop-avance' && echo "$o" | grep -q -- '--update' && ok "rails-plan-contract: --check-merged falla claro con el pin en rama no mergeada y dice como re-pinear" || ko "rails-plan-contract: --check-merged con pin no mergeado (rc=$rc: $o)"
REF=origin/feat rp --check-merged >/dev/null 2>&1 && ok "rails-plan-contract: --check-merged pasa si el pin esta en el ref" || ko "rails-plan-contract: --check-merged pasa si el pin esta en el ref"
(cd "$RP/api" && git merge -q --ff-only feat && git update-ref refs/remotes/origin/develop-avance HEAD) >/dev/null 2>&1
rp --check-merged >/dev/null 2>&1 && ok "rails-plan-contract: tras el merge de Rails el pin esta en develop-avance" || ko "rails-plan-contract: tras el merge el pin esta en develop-avance"
(cd "$RP/api" && git checkout -q -b next && echo '{"v":3}' > config/p/s.json && git commit -qam v3 && git checkout -q develop-avance && git merge -q --ff-only next && git update-ref refs/remotes/origin/develop-avance HEAD) >/dev/null 2>&1
rp >/dev/null 2>&1 && ko "rails-plan-contract: deriva sin --update debe fallar" || ok "rails-plan-contract: deriva del esquema vendorizado falla"
rp --update >/dev/null 2>&1
grep -q '^RAILS_BRANCH=develop-avance$' "$RP/os/contracts/rails/plans/plan_extract.v1.schema.SOURCE" && grep -q "^RAILS_SHA=$(git -C "$RP/api" rev-parse HEAD)$" "$RP/os/contracts/rails/plans/plan_extract.v1.schema.SOURCE" && ok "rails-plan-contract: --update re-pinea RAILS_BRANCH y RAILS_SHA a develop-avance" || ko "rails-plan-contract: --update re-pinea RAILS_BRANCH y RAILS_SHA"
rp >/dev/null 2>&1 && rp --check-merged >/dev/null 2>&1 && ok "rails-plan-contract: tras --update todo coincide y esta mergeado" || ko "rails-plan-contract: tras --update todo coincide"
# --- T-11: artifact-run.sh (job test desde el artefacto de build-tests, apagado por defecto) ---
chk "artifact-run: test-artifact-run.sh en verde (verify de arquitectura ELF, run-target, run-exact)" bash scripts/ci/test-artifact-run.sh
exit $fail
