#!/usr/bin/env bash
# Con CI_GATING y TREE_SKIP sin definir los workflows de api deben comportarse como los de la rama base. Describe cada job de ci.yml
# (needs, if, timeout) y compara la condición `if` efectiva. Efectiva(apagado) = `if` nuevo sin la cláusula
# `needs.plan.outputs.run == 'true'` (con CI_GATING apagado vale true en todo evento del baseline: lo prueba ci-plan.test.sh, replay)
# y, en el caller `test`, sin `!cancelled() &&` (el caller debe correr siempre que el evento sea PR para que el contexto requerido
# `test / RSpec` exista: el gobierno vive en la entrada plan_run de rspec.yml) == `if` del baseline. Idéntico para ci-gate, que en el
# baseline no existe. Los triggers (`on.pull_request.types`) y el grupo de concurrency son idénticos a los del baseline (L-1928: sin
# labeled/ready_for_review, un run no-op podría dejar fusionable un head rojo; ver nota D-01 en ci.yml).
# Además prueba rspec.yml (agregador RSpec, sin retry-shards) y deploy.yml (plan solo fuera de main, build/deploy igual que hoy).
# Uso: BASE_REF=origin/develop bash <este>
set -uo pipefail
BASE_REF=${BASE_REF:-origin/develop}; F=.github/workflows/ci.yml; R=.github/workflows/rspec.yml; D=.github/workflows/deploy.yml
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for f in $F $R $D; do git show "$BASE_REF:$f" > "$T/base.$(basename "$f")" || { echo "sin $BASE_REF:$f"; exit 2; }; done
desc() { ruby -ryaml -e '
  y = YAML.load_file(ARGV[0]); g = "needs.plan.outputs.run == '"'"'true'"'"'"
  y["jobs"].sort.each do |id, j|
    cond = j["if"].to_s.strip.sub(/\A\$\{\{\s*(.*?)\s*\}\}\z/m, "\\1")
    eff = cond
    if ARGV[1] == "new"
      eff = cond.sub(/\A#{Regexp.escape(g)}( && \((.*)\)| && (.*))?\z/m) { ($2 || $3).to_s }
      eff = eff.sub("!cancelled() && ", "") if id == "test"
      # D-11: con vars.CI_STATIC sin definir `vars.CI_STATIC != '"'"'on'"'"'` vale true; se retira como la cláusula del plan.
      eff = eff.sub(/\A\(?vars\.CI_STATIC != '"'"'on'"'"'\)?(?: && )?/, "")
    end
    gated = (cond.start_with?(g) || (id == "test" && j.dig("with", "plan_run").to_s.include?("needs.plan.outputs.run"))) ? "y" : "n"
    puts [id, j["name"], "needs=" + Array(j["needs"]).reject { |n| n == "plan" }.sort.join(","), "if=" + eff.to_s, "gated=" + gated, "timeout=" + j["timeout-minutes"].to_s].join(" | ")
  end' "$1" "$2"; }
desc "$T/base.ci.yml" base > "$T/b.txt"; desc "$F" new > "$T/n.txt"
echo "--- baseline"; cat "$T/b.txt"; echo "--- nuevo (condición efectiva con CI_GATING apagado)"; cat "$T/n.txt"
FAIL=0; PASS=0
while IFS= read -r line; do
  id=${line%% | *}
  b=$(grep "^$id | " "$T/b.txt" | sed 's/ | gated=. | timeout=.*//')
  n=$(grep "^$id | " "$T/n.txt" | sed 's/ | gated=. | timeout=.*//')
  if [ "$b" = "$n" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $id: base='$b' nuevo='$n'"; fi
done < "$T/b.txt"
rb() { ruby -ryaml -e "$1" "${@:2}"; }  # rb '<código ruby con ARGV[0]=yml>' <yml>
ck() { if eval "$2"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1"; fi; }
names() { rb "puts(YAML.load_file(ARGV[0])[%q(jobs)].map do |k,j| j[%q(name)]||k end.sort.join(%q(|)))" "$1"; }
nj=$(grep -vc -e '^plan | ' -e '^ci-gate | ' -e '^static | ' "$T/n.txt"); nb=$(wc -l < "$T/b.txt")
ck "ci.yml: no hay jobs nuevos salvo plan, ci-gate y static (D-11, apagado) (nuevos=$nj base=$nb)" '[ "$nj" -eq "$nb" ]'
ck "ci.yml: todo job del baseline está gobernado por plan" '[ "$(grep -v -e "^plan | " -e "^ci-gate | " -e "^static | " "$T/n.txt" | grep -vc "gated=y")" -eq 0 ]'
ck "ci.yml: todo job tiene timeout-minutes (D-09; el caller de workflow reutilizable `test` no admite el campo: lo llevan los jobs de rspec.yml)" '! grep -v "^test | " "$T/n.txt" | grep -q "timeout=$"'
ck "ci.yml: ci-gate depende de todos los jobs" '[ "$(rb "j=YAML.load_file(ARGV[0])[%q(jobs)]; puts (j.keys-[%q(ci-gate)]-j[%q(ci-gate)][%q(needs)]).size" $F)" = 0 ]'
Q="'"
Y() { ruby -ryaml -e 'y=YAML.load_file(ARGV[0]); puts eval(ARGV[1])' "$F" "$1"; }
ck "ci.yml: ci-gate: always() sin exclusión de runs no-op" '[ "$(Y "y[%q(jobs)][%q(ci-gate)][%q(if)]")" = "always()" ]'
ck "D-11: static apagado por defecto (if exige vars.CI_STATIC == on) y no es requerido por nombre nuevo" '[ "$(Y "y[%q(jobs)][%q(static)][%q(if)]")" = "needs.plan.outputs.run == ${Q}true${Q} && vars.CI_STATIC == ${Q}on${Q}" ]'
ck "ci.yml: caller test: corre en todo PR (test / RSpec nunca Expected)" '[ "$(Y "y[%q(jobs)][%q(test)][%q(if)]")" = "\${{ !cancelled() && github.event_name == ${Q}pull_request${Q} }}" ]'
ck "ci.yml: concurrency: grupo idéntico al baseline" '[ "$(Y "y[%q(concurrency)][%q(group)]")" = "$(rb "puts YAML.load_file(ARGV[0])[%q(concurrency)][%q(group)]" $T/base.ci.yml)" ]'
ck "ci.yml: sin ramas no-op en concurrency" '! Y "y[%q(concurrency)][%q(group)]" | grep -q "noop-"'
# D-2: comparacion ESTRUCTURAL (no el texto de `inspect`: Ruby >= 3.4 imprime {"contents" => "read"} y daba un FAIL falso).
ck "ci.yml: permisos: top-level contents read" '[ "$(Y "y[%q(permissions)] == {%q(contents)=>%q(read)}")" = true ]'
ck "ci.yml: ci-gate: la etiqueta se consume por API con aviso visible (sin || true)" 'grep -q "gh api -X DELETE .*labels/ci%3Arun.* || echo \"::warning::" "$F" && ! grep -q "gh pr edit" "$F"'
ck "ci.yml: head-state usa los shards reales, nunca el agregador test / RSpec ni el run actual" 'grep -q "CI_ANCHOR: test / RSpec shard 1,test / RSpec shard 2,test / RSpec shard 3,test / RSpec shard 4,test / RSpec shard 5,test / RSpec shard 6\$" "$F" && ! grep -E "^ *CI_(CHECKS|ANCHOR):" "$F" | grep -qE "(:|,) ?test / RSpec(,|\$)" && ! grep -E "^ *CI_(CHECKS|ANCHOR):" "$F" | grep -qE "(:|,) ?ci-gate"'
ck "ci.yml: nombres de checks iguales al baseline (+plan, +ci-gate)" '[ "$( (names $T/base.ci.yml | tr "|" "\n"; echo plan; echo ci-gate; echo static) | sort | tr "\n" "|")" = "$(names $F | tr "|" "\n" | sort | tr "\n" "|")" ]'
ck "ci.yml: concurrency sigue cancelando solo fuera de main" 'grep -q "cancel-in-progress: \${{ github.ref != .refs/heads/main. }}" "$F"'
PT='y = YAML.load_file(ARGV[0]); puts((y[true] || y["on"])["pull_request"].inspect)'
ck "ci.yml: on.pull_request.types idéntico a develop (sin labeled/ready_for_review)" '[ "$(rb "$PT" $F)" = "$(rb "$PT" $T/base.ci.yml)" ] && ! grep -Eq "^ *types:.*(labeled|ready_for_review)" "$F"'
ck "ci.yml: ci.yml NO usa TREE_SKIP (el push a main no se omite nunca)" '! grep -q "TREE_SKIP" "$F"'
ck "ci.yml: el caller test no pide actions: write" '! grep -q "actions: write" "$F"'
# D-08 solo-docs: apagado salvo vars.CI_DOCS_ONLY=on; sin paths-ignore; ningun `if` de job cambia (la omisión viaja por plan.outputs.run)
PS() { rb "s=YAML.load_file(ARGV[0])[%q(jobs)][%q(plan)][%q(steps)]; $1" $F; }
ck "D-08: el paso docs-only solo corre con vars.CI_DOCS_ONLY == on en un PR" '[ "$(PS "puts s.find { |x| x[%q(id)] == %q(docs) }[%q(if)]")" = "\${{ vars.CI_DOCS_ONLY == ${Q}on${Q} && github.event_name == ${Q}pull_request${Q} }}" ]'
ck "D-08: Decide recibe CI_DOCS_ONLY y DOCS_ONLY" '[ "$(PS "e=s.find { |x| x[%q(id)] == %q(plan) }[%q(env)]; puts [e[%q(CI_DOCS_ONLY)], e[%q(DOCS_ONLY)]].join(%q(|))")" = "\${{ vars.CI_DOCS_ONLY }}|\${{ steps.docs.outputs.docs_only }}" ]'
ck "D-08: sin paths-ignore ni paths en los workflows" '! grep -Eq "^ *paths(-ignore)?:" $F $R $D'
ck "D-08: ci-gate no consulta head-state en docs-only" 'grep -q "needs.plan.outputs.reason != .docs-only. && github.event_name == .pull_request." $F'
ck "D-08 (A-2): el job plan tiene permissions contents:read y pull-requests:read (ci-docs-only-pr.sh llama a pulls/{n} y pulls/{n}/files; en repo privado sin el permiso daria 403 y la funcion quedaria inerte)" '[ "$(rb "puts YAML.load_file(ARGV[0])[%q(jobs)][%q(plan)][%q(permissions)].sort.inspect" $F)" = "[[\"contents\", \"read\"], [\"pull-requests\", \"read\"]]" ]'
ck "D-08: outputs del plan sin cambios (run, reason, consume)" '[ "$(rb "puts YAML.load_file(ARGV[0])[%q(jobs)][%q(plan)][%q(outputs)].keys.sort.join(%q(,))" $F)" = "consume,reason,run" ]'
ck "D-08: la lista de rutas existe y el trigger no cambió (ya cubierto arriba)" '[ -s .github/ci-docs-only-paths.txt ]'
# rspec.yml
RJ() { rb "j=YAML.load_file(ARGV[0])[%q(jobs)]; $1" $R; }
ck "rspec.yml: sigue sin cambios el nombre del agregador (RSpec)" '[ "$(RJ "puts j[%q(rspec)][%q(name)]")" = "RSpec" ]'
ck "rspec.yml: el agregador corre siempre" '[ "$(RJ "puts j[%q(rspec)][%q(if)]")" = "always()" ]'
ck "rspec.yml: shards gobernados por plan_run" '[ "$(RJ "puts j[%q(shards)][%q(if)]")" = "inputs.plan_run == %q(true)" ] || [ "$(RJ "puts j[%q(shards)][%q(if)]")" = "inputs.plan_run == '"'"'true'"'"'" ]'
ck "rspec.yml: plan_run por defecto true (el caller de deploy.yml no cambia)" '[ "$(rb "puts YAML.load_file(ARGV[0])[true][%q(workflow_call)][%q(inputs)][%q(plan_run)][%q(default)]" $R)" = "true" ]'
ck "rspec.yml: sin retry-shards (D-18)" '! grep -q "retry-shards" $R && [ "$(RJ "puts j.key?(%q(retry-shards))")" = "false" ]'
ck "rspec.yml: timeout de shards (#1018) intacto" '[ "$(RJ "puts j[%q(shards)][%q(timeout-minutes)]")" = "$(rb "puts YAML.load_file(ARGV[0])[%q(jobs)][%q(shards)][%q(timeout-minutes)]" $T/base.rspec.yml)" ]'
ck "rspec.yml: agregador con timeout" '[ -n "$(RJ "puts j[%q(rspec)][%q(timeout-minutes)]")" ]'
ck "rspec.yml: el comentario «25 min hard stop» ya no contradice el timeout real" '! grep -q "25 min hard stop" $R'
ck "rspec.yml: el job shards conserva nombre y matriz" '[ "$(RJ "puts j[%q(shards)][%q(name)]")" = "RSpec shard \${{ matrix.shard }}" ] && [ "$(RJ "puts j[%q(shards)][%q(strategy)][%q(matrix)][%q(shard)].join(%q(,))")" = "1,2,3,4,5,6" ]'
# El agregador de rspec.yml: se extrae el paso y se ejecuta con casos (env SHARDS_RESULT, PLAN_RUN)
rb "s=YAML.load_file(ARGV[0])[%q(jobs)][%q(rspec)][%q(steps)].first; puts s[%q(run)]" $R > "$T/agg.sh"
ag() { env -i PATH="$PATH" SHARDS_RESULT="$1" PLAN_RUN="$2" bash "$T/agg.sh" >/dev/null 2>&1 && echo ok || echo red; }
ck "agregador: shards success -> verde" '[ "$(ag success true)" = ok ]'
ck "agregador: shards failure -> rojo" '[ "$(ag failure true)" = red ]'
ck "agregador: shards cancelled -> rojo" '[ "$(ag cancelled true)" = red ]'
ck "agregador: skipped con plan_run=false -> verde (plan decidió no correr)" '[ "$(ag skipped false)" = ok ]'
ck "agregador: skipped con plan caído (plan_run vacío) -> rojo" '[ "$(ag skipped "")" = red ]'
ck "agregador: skipped con plan_run=true -> rojo (nunca falso verde)" '[ "$(ag skipped true)" = red ]'
ck "agregador: success aunque plan_run venga vacío -> verde (llamada de deploy.yml sin entrada)" '[ "$(ag success "")" = ok ]'
# deploy.yml
DJ() { rb "j=YAML.load_file(ARGV[0])[%q(jobs)]; $1" $D; }
ck "deploy.yml: plan no corre en main (el deploy a producción no se toca)" '[ "$(DJ "puts j[%q(plan)][%q(if)]")" = "github.ref != '"'"'refs/heads/main'"'"'" ]'
ck "deploy.yml: TREE_SKIP solo en develop*, nunca main (env del plan con la guarda exacta)" '[ "$(DJ "puts j[%q(plan)][%q(steps)].map { |s| s.dig(%q(env), %q(TREE_SKIP)) }.compact.first")" = "\${{ startsWith(github.ref, ${Q}refs/heads/develop${Q}) && vars.TREE_SKIP || ${Q}${Q} }}" ]'
ck "deploy.yml: el test se omite solo fuera de main y con plan run=true" '[ "$(DJ "puts j[%q(test)][%q(if)]")" = "github.ref != '"'"'refs/heads/main'"'"' && needs.plan.outputs.run == '"'"'true'"'"'" ]'
ck "deploy.yml: build acepta test omitido en main (como hoy)" '[ "$(DJ "puts j[%q(build)][%q(if)].include?(%q(github.ref == %q(refs/heads/main%q) && needs.test.result == %q(skipped%q)))" | head -1)" != "" ]'
ck "deploy.yml: migrations/deploy/deploy-worker sin cambios de condición" 'for k in migrations deploy deploy-worker; do [ "$(DJ "puts j[%q($k)][%q(if)]")" = "$(rb "puts YAML.load_file(ARGV[0])[%q(jobs)][%q($k)][%q(if)]" $T/base.deploy.yml)" ] || exit 1; done'
ck "deploy.yml: nombres de los jobs existentes intactos" '[ "$(names $D | tr "|" "\n" | grep -v "^plan\$" | sort | tr "\n" "|")" = "$(names $T/base.deploy.yml | tr "|" "\n" | sort | tr "\n" "|")" ]'
ck "deploy.yml: el caller test no pide actions: write" '! grep -q "actions: write" $D'
# Condición de build (D-05): se evalúa en Ruby con las 3 combinaciones que importan
rb "puts j = YAML.load_file(ARGV[0])[%q(jobs)][%q(build)][%q(if)]" $D > "$T/buildif.txt"
bi() { ruby -e '
  cond = File.read(ARGV[0]).strip.sub(/\A\$\{\{\s*/, "").sub(/\s*\}\}\z/, "")
  ref, tres, qres, prun = ARGV[1..4]
  c = cond.gsub("!cancelled()", "true").gsub("github.ref == '"'"'refs/heads/main'"'"'", (ref == "main").to_s).gsub("github.ref != '"'"'refs/heads/main'"'"'", (ref != "main").to_s)
  c = c.gsub("needs.quality-gate.result", "%q(#{qres})").gsub("needs.test.result", "%q(#{tres})").gsub("needs.plan.outputs.run", "%q(#{prun})")
  puts(eval(c) ? "deploy" : "block")' "$T/buildif.txt" "$@"; }
# args: ref test_result quality_result plan_run
ck "build: develop, test success -> despliega" '[ "$(bi develop success success true)" = deploy ]'
ck "build: develop, test failure -> bloquea" '[ "$(bi develop failure success true)" = block ]'
ck "build: develop, test cancelled -> bloquea" '[ "$(bi develop cancelled success true)" = block ]'
ck "build: develop, test skipped y plan run=true -> bloquea (nunca despliega sin suite)" '[ "$(bi develop skipped success true)" = block ]'
ck "build: develop, test skipped y plan caído -> bloquea" '[ "$(bi develop skipped success "")" = block ]'
ck "build: develop, test skipped y árbol ya probado (run=false) -> despliega" '[ "$(bi develop skipped success false)" = deploy ]'
ck "build: main, test skipped -> despliega como hoy (plan omitido)" '[ "$(bi main skipped success "")" = deploy ]'
ck "build: main, quality-gate rojo -> bloquea" '[ "$(bi main skipped failure "")" = block ]'
# RPL de deploy.yml: con TREE_SKIP sin definir/vacío/off, TODO push o dispatch real de develop* de 30 días decide run=true (test corre, build exige la suite)
H=${CI_HIST_DIR:-}; RP=${CI_HIST_REPO:-standar-api}
if [ -f "$H/runs_$RP.jsonl" ]; then
  jq -r 'select(.path==".github/workflows/deploy.yml") | [.event, .head_branch] | @tsv' "$H/runs_$RP.jsonl" > "$T/dep.tsv"
  nd=$(grep -c "^push.develop" "$T/dep.tsv"); nm=$(grep -c "^push.main" "$T/dep.tsv")
  ck "replay deploy: hay pushes reales a develop* y a main ($nd / $nm)" '[ "$nd" -gt 50 ] && [ "$nm" -gt 5 ]'
  for v in UNSET TREE_SKIP= TREE_SKIP=off; do
    bad=0
    while IFS=$'\t' read -r ev br; do
      case "$br" in develop*) ;; *) continue ;; esac
      o=$(env -i PATH="$PATH" $( [ "$v" = UNSET ] || echo "$v" ) EVENT_NAME="$ev" TESTED=true bash .github/scripts/ci-plan.sh | tr "\n" " ")
      [ "$o" = "run=true reason=always consume=false " ] || bad=$((bad+1))
    done < "$T/dep.tsv"
    ck "replay deploy ($v): ningún push/dispatch de develop* omite la suite (incluso con TESTED=true)" '[ "$bad" -eq 0 ]'
  done
else echo "AVISO replay de deploy OMITIDO: CI_HIST_DIR=${H:-<sin definir>} sin runs_$RP.jsonl (define CI_HIST_DIR=<crudos> CI_HIST_REPO=<repo> para ejecutarlo)"; fi
# dependabot
DB=.github/dependabot.yml
ck "dependabot: rebase disabled y límite 3 en ambos ecosistemas" '[ "$(grep -c "rebase-strategy: disabled" $DB)" -eq 2 ] && [ "$(grep -c "open-pull-requests-limit: 3" $DB)" -eq 2 ]'
ck "dependabot: semanal y con grupos" '[ "$(grep -c "interval: weekly" $DB)" -eq 2 ] && [ "$(grep -c "groups:" $DB)" -eq 2 ]'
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
ck "ci-trigger.test.sh del repo en verde" 'bash .github/scripts/ci-trigger.test.sh >/dev/null'
echo "-- $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
