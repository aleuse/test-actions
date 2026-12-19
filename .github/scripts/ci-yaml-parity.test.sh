#!/usr/bin/env bash
# Con CI_GATING sin definir el CI debe comportarse como el de la rama base: describe cada job (needs, if, timeout) y compara la
# condición `if` efectiva. Efectiva(apagado) = `if` nuevo sin las cláusulas de gobierno (`needs.changes.outputs.run_ci == 'true'` y
# `...run_heavy == 'true'`, que con CI_GATING apagado valen true en todo evento del baseline: lo prueba ci-plan.test.sh, replay) y sin
# `!failure() && !cancelled() && !contains(needs.*.result, 'cancelled') && needs.changes.outputs.code == 'true'` de los deploys (NB-3: la guarda `cancelled` es obligatoria, ver abajo) (equivale al `success()` implícito del baseline:
# sus needs solo se omiten cuando code != true) == `if` del baseline. `on.pull_request.types`, `concurrency` y el `if` de ci-summary (always()) son IDENTICOS al baseline
# (sin labeled/ready_for_review: un run no-op podria pisar el ci-summary rojo del head, R2-B1; se anadiran tras un piloto). En os el plan vive DENTRO de `changes` (D-12: sin job nuevo) y
# `ci-summary` es el agregador requerido (hace de `ci-gate` sin renombrar el check). Uso: BASE_REF=origin/develop bash <este>  |  BASE_FILE=.github/scripts/fixtures/ci-baseline-pre-gating.yml bash <este>
set -uo pipefail
BASE_REF=${BASE_REF:-origin/develop}; F=.github/workflows/ci.yml
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# N-3 (revision ronda 2): el baseline puede ser un FIXTURE versionado (BASE_FILE=, el ci.yml de develop b43e0947 antes del gating) para correr en el CI
# de GitHub (checkout superficial, sin origin/develop) y seguir valido tras integrar: invariante «apagado == baseline congelado». Con BASE_FILE no se
# ejecutan las comprobaciones que necesitan historial git (`git diff $BASE_REF`). Regenerar el fixture a conciencia si develop cambia de semantica.
if [ -n "${BASE_FILE:-}" ]; then cp "$BASE_FILE" "$T/base.yml" || { echo "sin $BASE_FILE"; exit 2; }
else git show "$BASE_REF:$F" > "$T/base.yml" || { echo "sin $BASE_REF:$F"; exit 2; }; fi
desc() { ruby -ryaml -e '
  y = YAML.load_file(ARGV[0])
  y["jobs"].sort.each do |id, j|
    cond = j["if"].to_s.strip
    eff = cond
    if ARGV[1] == "new"
      eff = eff.gsub("needs.changes.outputs.run_ci == '"'"'true'"'"' && ", "").gsub("needs.changes.outputs.run_heavy == '"'"'true'"'"' && ", "")
      eff = eff.sub("!failure() && !cancelled() && !contains(needs.*.result, '"'"'cancelled'"'"') && needs.changes.outputs.code == '"'"'true'"'"' && ", "") if id.start_with?("deploy-")
      # D-11: variante apagada. Sin CI_FUSE_STATIC, lint/security conservan su condicion (se quita solo la clausula de la variable) y `static` no existe.
      eff = eff.gsub(" && vars.CI_FUSE_STATIC != '"'"'on'"'"'", "")
      eff = "" if eff == "vars.CI_FUSE_STATIC != '"'"'on'"'"'"
      # D-08: security corre tambien en solo-docs (escaneo de secretos): se compara contra el baseline con `code` reinyectado.
      eff = "needs.changes.outputs.code == '"'"'true'"'"'" if id == "security" && eff == ""
      # D-13: variante apagada de 6 shards. Sin CI_SHARDS6 el job de 8 conserva su condicion y test-integration-6 no existe.
      eff = eff.gsub(" && vars.CI_SHARDS6 != '"'"'on'"'"'", "")
      # T-11: variante apagada. Sin CI_TEST_FROM_ARTIFACT el job `test` conserva su condicion y test-from-artifact no existe.
      eff = eff.gsub(" && vars.CI_TEST_FROM_ARTIFACT != '"'"'on'"'"'", "")
    end
    gated = (cond.include?("needs.changes.outputs.run_ci == '"'"'true'"'"'") || cond.include?("needs.changes.outputs.run_heavy == '"'"'true'"'"'")) ? "y" : "n"
    heavy = cond.include?("needs.changes.outputs.run_heavy == '"'"'true'"'"'") ? "y" : "n"
    next if ARGV[1] == "new" && (id == "static" || id == "test-integration-6" || id == "test-from-artifact")
    puts [id, j["name"], "needs=" + (Array(j["needs"]) - (ARGV[1] == "new" ? ["static", "test-integration-6", "test-from-artifact"] + (id.start_with?("deploy-") ? ["build-tests"] : []) : [])).sort.join(","), "if=" + eff.to_s, "gated=" + gated, "heavy=" + heavy, "timeout=" + j["timeout-minutes"].to_s].join(" | ")
  end' "$1" "$2"; }
desc "$T/base.yml" base > "$T/b.txt"; desc "$F" new > "$T/n.txt"
echo "--- baseline"; cat "$T/b.txt"; echo "--- nuevo (condición efectiva con CI_GATING apagado)"; cat "$T/n.txt"
FAIL=0; PASS=0
while IFS= read -r line; do
  id=${line%% | *}
  b=$(grep "^$id | " "$T/b.txt" | sed 's/ | gated=. | heavy=. | timeout=.*//')
  n=$(grep "^$id | " "$T/n.txt" | sed 's/ | gated=. | heavy=. | timeout=.*//')
  if [ "$b" = "$n" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $id: base='$b' nuevo='$n'"; fi
done < "$T/b.txt"
rb() { ruby -ryaml -e "$1" "${@:2}"; }  # rb '<código ruby con ARGV[0]=yml>' <yml>
ck() { if eval "$2"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1"; fi; }
ck "mismos jobs que el baseline salvo las variantes apagadas static (D-11), test-integration-6 (D-13) y test-from-artifact (T-11); el plan vive en changes (D-12)" 'cut -d" " -f1 "$T/b.txt" | cmp -s - <(cut -d" " -f1 "$T/n.txt")'
ck "todo job salvo changes, ci-summary y static (D-11; ya excluido de la descripción) está gobernado por run_ci o run_heavy" '[ "$(grep -v -e "^changes | " -e "^ci-summary | " "$T/n.txt" | grep -vc "gated=y")" -eq 0 ]'
ck "solo lint/test/build-tests/test-integration/ratchet son «heavy» (los que D-05 omite en push)" '[ "$(grep "heavy=y" "$T/n.txt" | cut -d" " -f1 | sort | tr "\n" " ")" = "build-tests lint ratchet test test-integration " ]'
ck "los deploys, build, migrations y security NO dependen de run_heavy (D-05 los mantiene)" '! grep -E "^(deploy-staging|deploy-production|build|migrations|security) \|.*heavy=y" "$T/n.txt"'
ck "todo job con steps tiene timeout-minutes (D-09)" '! grep -E "^[a-z-]+ \|.*timeout=$" "$T/n.txt" | grep -v -e "^deploy-staging " -e "^deploy-production "'
ck "deploy-staging.yml: todos los jobs con timeout-minutes (D-09)" '[ "$(rb "puts(YAML.load_file(ARGV[0])[%q(jobs)].values.count do |j| j[%q(timeout-minutes)].nil? end)" .github/workflows/deploy-staging.yml)" = 0 ]'
Q="'"
Y() { ruby -ryaml -e 'y=YAML.load_file(ARGV[0]); puts eval(ARGV[1])' "$F" "$1"; }
ck "static (D-11): apagado por defecto (if exige CI_FUSE_STATIC == 'on'), y lint/security se apagan solo con esa variable" '[ "$(Y "y[%q(jobs)][%q(static)][%q(if)]")" = "vars.CI_FUSE_STATIC == '"'"'on'"'"' && needs.changes.outputs.run_ci == '"'"'true'"'"'" ] && grep -c "vars.CI_FUSE_STATIC != .on." "$F" | grep -q "^2$"'
ck "static (D-11): deploys y ci-summary dependen de static; CI_CHECKS lo lista" '[ "$(rb "j=YAML.load_file(ARGV[0])[%q(jobs)]; puts [%q(deploy-staging),%q(deploy-production),%q(ci-summary)].count{|k| j[k][%q(needs)].include?(%q(static))}" $F)" = 3 ] && grep -qE "CI_CHECKS: lint,security,static," "$F"'
ck "ci-summary (= ci-gate) depende de todos los jobs" '[ "$(rb "j=YAML.load_file(ARGV[0])[%q(jobs)]; puts (j.keys-[%q(ci-summary)]-j[%q(ci-summary)][%q(needs)]).size" $F)" = 0 ]'
ck "ci-summary: if == always() (como el baseline; un skipped no debe poder pisar el rojo)" '[ "$(Y "y[%q(jobs)][%q(ci-summary)][%q(if)]")" = "always()" ]'
ck "on.pull_request.types idéntico al baseline (sin labeled/ready_for_review)" '[ "$(rb "puts YAML.load_file(ARGV[0])[true][%q(pull_request)].inspect" $F)" = "$(rb "puts YAML.load_file(ARGV[0])[true][%q(pull_request)].inspect" $T/base.yml)" ] && ! grep -qE "labeled|ready_for_review" <(sed -n "/^on:/,/^concurrency:/p" "$F" | grep -v "^ *#")'
ck "changes corre siempre (el plan vive ahí): sin if de gobierno" '[ -z "$(Y "y[%q(jobs)][%q(changes)][%q(if)].to_s")" ]'
ck "concurrency idéntica al baseline (sin grupos noop)" '[ "$(rb "puts YAML.load_file(ARGV[0])[%q(concurrency)].inspect" $F)" = "$(rb "puts YAML.load_file(ARGV[0])[%q(concurrency)].inspect" $T/base.yml)" ] && ! grep -q "noop-" "$F"'
ck "ci-summary: la etiqueta se consume por API con aviso visible (sin || true ni gh pr edit)" 'grep -q "gh api -X DELETE .*labels/ci%3Arun.* || echo \"::warning::" "$F" && ! grep -q "gh pr edit" "$F"'
CHK=$(grep -E "^ *CI_CHECKS:" "$F" | head -1 | sed "s/^ *CI_CHECKS: *//")
ck "CI_CHECKS incluye los 8 shards test-integration (shard N/8)" '(for i in 1 2 3 4 5 6 7 8; do case ",$CHK," in *",test-integration (shard $i/8),"*) ;; *) exit 1;; esac; done)'
ANC=$(grep -E "^ *CI_ANCHOR:" "$F" | head -1 | sed "s/^ *CI_ANCHOR: *//")
WANT="test"; for i in 1 2 3 4 5 6 7 8; do WANT="$WANT,test-integration (shard $i/8)"; done
ck "CI_ANCHOR del YAML = test + los 8 shards (producción = pruebas)" '[ "$ANC" = "$WANT" ]'
ck "CI_CHECKS sin agregadores (ci-summary)" 'case ",$CHK," in *",ci-summary,"*) false;; *) true;; esac'
# head-state con un `gh` de doble: un shard rojo con ratchet en success (ratchet cuenta fallos como ejecutados) NO puede dar passed.
mkdir -p "$T/bin"; printf '#!/usr/bin/env bash\ncat "$FAKE_CHECKS"\n' > "$T/bin/gh"; chmod +x "$T/bin/gh"
hsx() { env -i PATH="$T/bin:$PATH" FAKE_CHECKS="$T/checks" REPO=o/r HEAD_SHA=abc CI_CHECKS="$CHK" CI_ANCHOR="$ANC" bash .github/scripts/ci-tree-status.sh head-state; }
mk() { local bad=$1 ts=2026-01-01T00:00:01Z; : > "$T/checks"; local n
  for n in lint security test build-tests ratchet migrations build; do printf '{"name":"%s","status":"completed","conclusion":"success","started_at":"%s"}\n' "$n" "$ts" >> "$T/checks"; done
  for i in 1 2 3 4 5 6 7 8; do c=success; [ "$i" = "$bad" ] && c=failure; printf '{"name":"test-integration (shard %s/8)","status":"completed","conclusion":"%s","started_at":"%s"}\n' "$i" "$c" "$ts" >> "$T/checks"; done; }
mk 0; ck "head-state: todo verde con los 8 shards => passed" '[ "$(hsx)" = passed ]'
mk 3; ck "head-state: shard 3/8 en failure + ratchet success => failed" '[ "$(hsx)" = failed ]'
mk 0; grep -v "shard 3/8" "$T/checks" > "$T/c2"; mv "$T/c2" "$T/checks"; ck "head-state: shard 3/8 ausente + test success => none (no passed)" '[ "$(hsx)" = none ]'
mk 0; sed -i.bak 's/\(shard 3\/8)","status":"completed","conclusion":"\)success/\1skipped/' "$T/checks"; ck "head-state: shard 3/8 omitido => none" '[ "$(hsx)" = none ]'
ck "el check requerido sigue llamándose ci-summary" '[ "$(rb "puts YAML.load_file(ARGV[0])[%q(jobs)][%q(ci-summary)][%q(name)]" $F)" = "ci-summary" ]'
ck "nombres de jobs/checks iguales al baseline (salvo static y test-integration-6, variantes apagadas; test-from-artifact se llama test como el real)" '[ "$(rb "puts(YAML.load_file(ARGV[0])[%q(jobs)].map do |k,j| next if k==%q(static) || k==%q(test-integration-6) || k==%q(test-from-artifact); j[%q(name)]||k end.compact.sort.join(%q(|)))" $F)" = "$(rb "puts(YAML.load_file(ARGV[0])[%q(jobs)].map do |k,j| j[%q(name)]||k end.sort.join(%q(|)))" $T/base.yml)" ]'
# D-13: la variante de 6 shards es copia del job de 8 salvo lo declarado (nombre, matriz, particion, pesos, condicion). Si alguien edita uno y no el otro, esto falla.
rb 'j=YAML.load_file(ARGV[0])["jobs"]; puts [j["test-integration"], j["test-integration-6"]].map{|x| x.to_yaml}.join("@@@@")' "$F" > "$T/ti.txt"
cat > "$T/cmp.py" <<'PY'
import sys,re
a,b=open(sys.argv[1]).read().split("@@@@")
a=a.replace("/8","/6").replace("    - 7\n    - 8\n","").replace("ci/tanda-weights.tsv","ci/tanda-weights-fresh.tsv").replace("vars.CI_SHARDS6 != 'on'","vars.CI_SHARDS6 == 'on'")
n=lambda x: re.sub(r"\s+"," ",x)
if n(a)!=n(b): print("difieren"); sys.exit(1)
PY
ck "D-13: test-integration-6 == test-integration con /8->/6, matriz 1..6, pesos frescos y condicion de la variable" 'python3 "$T/cmp.py" "$T/ti.txt"'
ck "D-13: CI_CHECKS_6/CI_ANCHOR_6 = test + los 6 shards /6, y el ratchet de 6 usa shards=6" '[ "$(grep -E "^ *CI_ANCHOR_6:" "$F" | sed "s/^ *CI_ANCHOR_6: *//")" = "test,test-integration (shard 1/6),test-integration (shard 2/6),test-integration (shard 3/6),test-integration (shard 4/6),test-integration (shard 5/6),test-integration (shard 6/6)" ] && grep -q "jq .\.shards = 6. " "$F"'
# I-1 (revision delta): CI_CHECKS_6 debe listar los mismos jobs NO-matriz que CI_CHECKS (p. ej. `static`, D-11) y en el mismo orden; solo cambian los shards (/8 -> /6).
# Si D-13 se activa junto a D-11, `head-state` ignoraria un `static` rojo de un head previo y un `labeled` ajeno podria republicar verde.
CHK6=$(grep -E "^ *CI_CHECKS_6:" "$F" | head -1 | sed "s/^ *CI_CHECKS_6: *//")
nonmatrix() { printf '%s' "$1" | tr ',' '\n' | grep -v '^test-integration (shard ' | tr '\n' ','; }
ck "I-1: CI_CHECKS_6 lista los mismos jobs no-matriz que CI_CHECKS (incluido static), en el mismo orden" '[ -n "$(nonmatrix "$CHK6")" ] && [ "$(nonmatrix "$CHK")" = "$(nonmatrix "$CHK6")" ]'
ck "I-1: CI_CHECKS_6 incluye static" 'case ",$CHK6," in *,static,*) true;; *) false;; esac'
ck "I-1: CI_CHECKS_6 incluye los 6 shards /6 y ningun /8" '(for i in 1 2 3 4 5 6; do case ",$CHK6," in *",test-integration (shard $i/6),"*) ;; *) exit 1;; esac; done; case "$CHK6" in *"/8)"*) exit 1;; esac)'
# I-2: test-integration-6 en `needs` de AMBOS deploys (si falta, un deploy podria salir con la variante de 6 shards en rojo).
ck "I-2: deploy-staging y deploy-production tienen test-integration-6 en needs" '[ "$(rb "j=YAML.load_file(ARGV[0])[%q(jobs)]; puts [%q(deploy-staging),%q(deploy-production)].count{|k| j[k][%q(needs)].include?(%q(test-integration-6))}" $F)" = 2 ]'
ck "I-2: deploy-staging.needs == deploy-production.needs (mismas puertas)" '[ "$(rb "j=YAML.load_file(ARGV[0])[%q(jobs)]; puts j[%q(deploy-staging)][%q(needs)].sort.join(%q(,))" $F)" = "$(rb "j=YAML.load_file(ARGV[0])[%q(jobs)]; puts j[%q(deploy-production)][%q(needs)].sort.join(%q(,))" $F)" ]'
ck "nombre de la matriz test-integration intacto" 'grep -q "name: test-integration (shard \${{ matrix.shard }}/8)" "$F"'
ck "concurrency: sigue sin cancelar en push (D-10)" 'grep -q "cancel-in-progress: \${{ github.event_name == .pull_request. }}" "$F"'
ck "TREE_SKIP solo en develop* (main no se toca)" 'grep -q "TREE_SKIP: \${{ startsWith(github.ref, .refs/heads/develop.) && vars.TREE_SKIP" "$F"'
# Guarda B-1 (revision 18-dic): ningun test target / bin / example / bench nuevo respecto al baseline (Cargo los autodescubre: un .rs suelto
# cambia target/ci-exes.txt y la compilacion del CI por defecto => apagado != base). Si algun dia hay que anadir uno, que sea una decision explicita.
if [ -z "${BASE_FILE:-}" ]; then
ck "sin test targets/bins/examples/benches no declarados (autodescubiertos por Cargo) respecto al baseline" '[ -z "$(git diff --name-only --diff-filter=AR "$BASE_REF" -- "crates/*/tests/*" "crates/*/src/bin/*" "crates/*/examples/*" "crates/*/benches/*" "crates/*/build.rs" "tests/*" "*Cargo.toml" "Cargo.lock")" ]'
ck "dependabot.yml sin cambios (el plan no lo pide en os)" '[ -z "$(git diff "$BASE_REF" -- .github/dependabot.yml)" ]'
fi
# Paso `derive` de changes (run_ci/run_heavy a partir de la decisión del plan): se extrae del YAML y se ejecuta con casos.
rb "y=YAML.load_file(ARGV[0])[%q(jobs)][%q(changes)][%q(steps)].find{|s| s[%q(id)]==%q(derive)}; puts y[%q(run)]" "$F" > "$T/derive.sh"
dv() { local o="$T/out.$RANDOM"; : > "$o"; env -i PATH="$PATH" GITHUB_OUTPUT="$o" PLAN_RUN="$1" PLAN_REASON="$2" bash "$T/derive.sh" >/dev/null && tr '\n' ' ' < "$o"; }
ck "derive: run=true -> run_ci y run_heavy" '[ "$(dv true ready)" = "run_ci=true run_heavy=true " ]'
ck "derive: tested-tree -> run_ci sin run_heavy (D-05 mantiene build/migrations/deploy)" '[ "$(dv false tested-tree)" = "run_ci=true run_heavy=false " ]'
for r in draft no-label other-label noop-off; do ck "derive: $r -> nada corre" '[ "$(dv false '"$r"')" = "run_ci=false run_heavy=false " ]'; done
ck "derive: plan sin salida (changes falló) -> nada corre" '[ "$(dv "" "")" = "run_ci=false run_heavy=false " ]'
# --- T-11 (variante apagada, vars.CI_TEST_FROM_ARTIFACT=on): `test` desde el artefacto de build-tests ---
# Con la variable sin definir el grafo efectivo es el del baseline (lo comprueba desc() arriba: `test` conserva su `if` sin la clausula y la variante
# no existe). Con ella, EXACTAMENTE uno de los dos corre (condiciones complementarias) y la variante conserva el nombre de check `test`, la arquitectura
# de build-tests, el mismo paso de shape-checks, las mismas pruebas y nada que recompile.
cat > "$T/t11.rb" <<'RUBY'
c = YAML.load_file(ARGV[0])["jobs"]; t = c["test"]; v = c["test-from-artifact"]; bt = c["build-tests"]
def r(name, cond) puts((cond ? "ok " : "FAIL ") + name) end
r "T-11: existe test-from-artifact", !v.nil?
exit if v.nil?
base_if = t["if"].to_s.sub(" && vars.CI_TEST_FROM_ARTIFACT != 'on'", "")
r "T-11: `test` solo pierde la ejecucion con la variable (if = baseline + && vars.CI_TEST_FROM_ARTIFACT != 'on')", t["if"].to_s == base_if + " && vars.CI_TEST_FROM_ARTIFACT != 'on'" && t["needs"] == "changes"
r "T-11: la variante corre solo con la variable (mismo if con == 'on'): condiciones complementarias", v["if"].to_s == base_if + " && vars.CI_TEST_FROM_ARTIFACT == 'on'"
r "T-11: la variante se llama `test` (check requerido/ancla de head-state sin cambiar)", v["name"] == "test"
r "T-11: needs de la variante = changes + build-tests (sin esto no hay artefacto)", Array(v["needs"]).sort == %w[build-tests changes]
r "T-11: runs-on de la variante == runs-on de build-tests (misma arquitectura: selector ARM de D-14)", v["runs-on"] == bt["runs-on"] && v["runs-on"].to_s.include?("needs.changes.outputs.arm")
r "T-11: timeout y permisos como `test`", v["timeout-minutes"] == t["timeout-minutes"] && v["permissions"] == t["permissions"]
vs = v["steps"]; ts = t["steps"]
sc = ->(s) { s.find { |x| x["name"].to_s.start_with?("Shape checks") } }
r "T-11: shape-checks identico al de `test` (misma guarda en ambas rutas)", sc.(vs) && sc.(vs) == sc.(ts)
%w[pins].each { |i| r "T-11: paso #{i} identico", vs.find { |x| x["id"] == i } == ts.find { |x| x["id"] == i } }
r "T-11: checkouts de gateway y agents identicos a los de `test`", vs.select { |x| x["name"].to_s.start_with?("Checkout standar-") } == ts.select { |x| x["name"].to_s.start_with?("Checkout standar-") }
raw = vs.map { |x| [x["name"], x["uses"], x["run"], (x["with"] || {}).to_s].join(" ") }.join("\n")
r "T-11: la variante no instala Rust ni usa rust-cache ni free-disk (el ahorro)", raw !~ /rustup|rust-cache|free-disk/
r "T-11: la variante no invoca cargo (no recompila)", vs.reject { |x| x["name"].to_s.start_with?("Shape checks") }.map { |x| x["run"].to_s.lines.reject { |l| l =~ /^\s*#/ }.join }.none? { |l| l =~ /(^|[\s;&|(])cargo\s/ }
dl = vs.index { |x| x["uses"].to_s.include?("download-artifact") }; vf = vs.index { |x| x["run"].to_s.include?("artifact-run.sh verify") }
ut = vs.index { |x| x["name"].to_s.start_with?("Unit tests") }; un = vs.index { |x| x["run"].to_s =~ /tar -xf/ }
r "T-11: descarga el artefacto aios-test-bins de ESTE run (sin run-id ni otro nombre)", dl && vs[dl]["with"]["name"] == "aios-test-bins" && !vs[dl]["with"].key?("run-id") && !vs[dl]["with"].key?("github-token")
r "T-11: orden descarga -> descomprime -> verifica arquitectura -> pruebas", dl && un && vf && ut && dl < un && un < vf && vf < ut
orig_unit = ts.find { |x| x["name"].to_s.start_with?("Unit tests") }["run"].to_s
var_unit = vs[ut]["run"].to_s
r "T-11: pruebas unitarias = las de `test` + --exes-file target/ci-exes.txt (mismos filtros y salto de entorno)", var_unit.gsub(" --exes-file target/ci-exes.txt", "") == orig_unit && var_unit.include?("--exes-file target/ci-exes.txt")
r "T-11: mismas variables JUnit (O-01) en las pruebas unitarias", vs[ut]["env"] == ts.find { |x| x["name"].to_s.start_with?("Unit tests") }["env"]
r "T-11: P013 por artefacto (aios-cas bundle_parts_race, exige 1 passed)", raw.include?("artifact-run.sh run-target target/ci-exes.txt aios-cas bundle_parts_race")
r "T-11: memoria 500k por artefacto (aios-core, --ignored, nombre exacto del original)", raw.include?("artifact-run.sh run-exact target/ci-exes.txt aios-core import_extractor::tests::memory::a_500k_cell_sheet_materializes_within_the_worker_memory --ignored") && ts.map { |x| x["run"].to_s }.join.include?("import_extractor::tests::memory::a_500k_cell_sheet_materializes_within_the_worker_memory")
%w[Upload\ JUnit Job\ summary Upload\ failure].each { |n| r "T-11: paso «#{n}» presente en ambos", vs.any? { |x| x["name"].to_s.start_with?(n) } && ts.any? { |x| x["name"].to_s.start_with?(n) } }
up = vs.find { |x| x["name"].to_s.start_with?("Upload JUnit") }; uo = ts.find { |x| x["name"].to_s.start_with?("Upload JUnit") }
r "T-11: JUnit con el mismo nombre de artefacto (a${run_attempt}) y condicion que `test`", up == uo
fl = vs.find { |x| x["name"].to_s.start_with?("Upload failure") }; fo = ts.find { |x| x["name"].to_s.start_with?("Upload failure") }
r "T-11: logs de fallo con el mismo nombre de artefacto que `test`", fl == fo
r "NB-2 (ronda 5): deploy-staging y deploy-production esperan a build-tests DIRECTAMENTE (un build-tests rojo no depende de que failure() vea el fallo transitivo)", %w[deploy-staging deploy-production].all? { |k| c[k]["needs"].include?("build-tests") }
js = ->(jobs) { s = jobs["steps"].find { |x| x["name"].to_s.start_with?("Job summary") }; s }
r "NB-5 (ronda 5): el paso «Job summary» de la variante conserva `if: always()` (resumen tambien en rojo)", (js.(v) || {})["if"].to_s.strip == "always()"
r "NB-5 (ronda 5): verify de la variante lee target/ci-exes.txt", vs.any? { |x| x["run"].to_s.strip == "bash scripts/ci/artifact-run.sh verify target/ci-exes.txt" }
r "T-11: deploy-staging, deploy-production y ci-summary esperan a la variante", %w[deploy-staging deploy-production ci-summary].all? { |k| c[k]["needs"].include?("test-from-artifact") }
RUBY
RB_T11=$(ruby -ryaml "$T/t11.rb" "$F") || { FAIL=$((FAIL+1)); echo "FAIL T-11: el verificador estructural fallo"; }
while IFS= read -r line; do case "$line" in ok\ *) PASS=$((PASS+1)) ;; "") ;; *) FAIL=$((FAIL+1)); echo "$line" ;; esac; done <<<"$RB_T11"
[ "$(grep -c '^ok ' <<<"$RB_T11")" -ge 21 ] || { FAIL=$((FAIL+1)); echo "FAIL T-11: menos de 21 comprobaciones ejecutadas"; }
# --- D-01 diseño B2 (ci-trigger.yml + re-run): estructura y seguridad; nada de esto cambia el comportamiento con CI_GATING apagado ---
# Las comprobaciones estructurales las hace un solo script ruby (imprime «ok <nombre>» o «FAIL <nombre>» por comprobación).
BASEYML="$T/base.yml"; [ -f "$BASEYML" ] || BASEYML="$T/base.ci.yml"
RB_OUT=$(ruby -ryaml - "$F" .github/workflows/ci-trigger.yml "$BASEYML" <<'RUBY'
ci, tr, base = ARGV
c = YAML.load_file(ci); t = YAML.load_file(tr); b = YAML.load_file(base)
raw_tr = File.read(tr); code_tr = raw_tr.lines.reject { |l| l =~ /^\s*#/ }.join
def r(name, cond) puts((cond ? "ok " : "FAIL ") + name) end
job = t["jobs"]["rerun"]
r "ci-trigger.yml: solo labeled y ready_for_review", t[true]["pull_request"]["types"].sort == %w[labeled ready_for_review]
r "ci-trigger.yml: sin workflow_dispatch/pull_request_target/dispatches (sus checks no cuentan; código del PR con secretos)", code_tr !~ /workflow_dispatch|pull_request_target|workflow run|\/dispatches/
r "ci-trigger.yml: un solo job (rerun)", t["jobs"].keys == ["rerun"]
r "ci-trigger.yml: permisos mínimos del job", job["permissions"] == { "actions" => "write", "pull-requests" => "write", "contents" => "read" }
r "ci-trigger.yml: permisos del workflow solo contents: read", t["permissions"] == { "contents" => "read" }
["vars.CI_GATING == 'on'", "github.event.pull_request.head.repo.full_name == github.repository", "!= 'dependabot[bot]'",
 "github.event.pull_request.draft == false", "startsWith(github.event.pull_request.head.ref, 'agent/')", "vars.CI_GATING_HUMANS == 'on'",
 "github.event.label.name == 'ci:run'", "github.event.action == 'ready_for_review'"].each do |cl|
  r "ci-trigger.yml: el if del job incluye «#{cl}»", job["if"].include?(cl)
end
r "ci-trigger.yml: checkout del head del PR sin persistir credenciales", raw_tr.include?("ref: ${{ github.event.pull_request.head.sha }}") && raw_tr.include?("persist-credentials: false")
r "ci-trigger.yml: valores del evento a los scripts solo por env (sin ${{ }} dentro de run:)", job["steps"].none? { |s| s["run"].to_s.include?("${{") }
r "ci-trigger.yml: SIN paso de «volver a borrador» (gh pr ready --undo no funciona con GITHUB_TOKEN: H2 del sandbox)", code_tr !~ /--undo/ && job["steps"].none? { |s| s["if"].to_s.include?("failure()") }
r "ci-trigger.yml: timeout del job cubre la espera de 30 min (N3)", job["timeout-minutes"].to_i >= 35
r "ci-trigger.yml: concurrency sin cancelar y grupo propio para etiquetas ajenas", t["concurrency"]["cancel-in-progress"] == false && t["concurrency"]["group"].include?("|| github.run_id")
r "ci-trigger.yml: invoca ci-trigger.sh run con el head exacto", raw_tr.include?("HEAD_SHA: ${{ github.event.pull_request.head.sha }}") && raw_tr.include?("bash .github/scripts/ci-trigger.sh run")
steps = c["jobs"].values.flat_map { |j| j["steps"] || [] }
live = steps.find { |s| s["id"] == "live" }
r "ci.yml: paso live solo en re-run con gating on (apagado no hace nada)", live && live["if"] == "github.event_name == 'pull_request' && github.run_attempt > 1 && vars.CI_GATING == 'on'" && live["run"] == "bash .github/scripts/ci-trigger.sh live"
r "ci.yml: el paso live NO tolera fallos (sin continue-on-error: si el GET vivo falla el plan y ci-gate quedan en rojo, B1)", live && !live.key?("continue-on-error")
pe = (steps.find { |s| s["id"] == "plan" } || {})["env"] || {}
r "ci.yml: el plan recibe RERUN, LIVE_DRAFT y LIVE_LABELS del paso live", pe["RERUN"] == "${{ github.run_attempt > 1 && 'true' || '' }}" && pe["LIVE_DRAFT"] == "${{ steps.live.outputs.draft }}" && pe["LIVE_LABELS"] == "${{ steps.live.outputs.labels }}"
ve = (steps.find { |s| s["id"] == "verdict" } || {})["env"] || {}
r "ci.yml: el veredicto recibe DRAFT_RED (vars.CI_GATING_DRAFT_RED; sin definir = borrador rojo con gating on)", ve["DRAFT_RED"] == "${{ vars.CI_GATING_DRAFT_RED }}"
r "ci.yml: workflow_dispatch igual que el baseline (D-01 no lo añade: sus checks no cuentan)", c[true].key?("workflow_dispatch") == b[true].key?("workflow_dispatch")
r "ci.yml: sin ready_for_review fuera de comentarios (no hay run no-op de esos eventos)", File.read(ci).lines.reject { |l| l =~ /^\s*#/ }.none? { |l| l.include?("ready_for_review") }
RUBY
) || { FAIL=$((FAIL+1)); echo "FAIL D-01: el verificador estructural falló (YAML roto o clave ausente)"; }
while IFS= read -r line; do
  case "$line" in ok\ *) PASS=$((PASS+1)) ;; "") ;; *) FAIL=$((FAIL+1)); echo "$line" ;; esac
done <<<"$RB_OUT"
[ "$(grep -c '^ok ' <<<"$RB_OUT")" -ge 23 ] || { FAIL=$((FAIL+1)); echo "FAIL D-01: menos de 23 comprobaciones estructurales ejecutadas"; }
ck "NB-3: deploy-staging y deploy-production llevan !contains(needs.*.result, 'cancelled') en su if" '( cd ecs && . tests/lib-guards.sh && [ -z "$(deploy_cancel_guard_missing ../.github/workflows/ci.yml)" ] )'
ck "ci-trigger.test.sh del repo en verde" 'bash .github/scripts/ci-trigger.test.sh >/dev/null'
echo "-- $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
