#!/usr/bin/env bash
# Variante api de la canónica devx/tools/ci/nightly/nightly-inert.test.sh (+ runner_arch=x64, inputs de rspec.yml): ver docs/ci.md «Copias canónicas y divergencias».
# D-16: el workflow nocturno está APAGADO e INERTE por construcción (sin red). Desde la raíz del repo: bash .github/scripts/nightly-inert.test.sh
# (1) triggers: solo schedule y workflow_dispatch (nunca pull_request/push: no puede gastar CI en PRs); (2) `decide` exige vars.CI_NIGHTLY == 'on' y la rama
# por defecto; (3) todo otro job depende de `decide` directa o transitivamente (con CI_NIGHTLY sin definir quedan omitidos: 0 minutos);
# (4) ningún job usa secretos; (5) sin e2e contra staging (ninguna mención a staging fuera de comentarios).
set -uo pipefail
F=${1:-.github/workflows/ci-nightly.yml}
FAIL=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; FAIL=1; }
rb() { ruby -ryaml -e "$1" "$F"; }
[ "$(rb 'puts YAML.load_file(ARGV[0])[true].keys.sort.join(",")')" = "schedule,workflow_dispatch" ] && ok "triggers: solo schedule y workflow_dispatch" || ko "triggers"
rb 'd=YAML.load_file(ARGV[0])["jobs"]["decide"]["if"].to_s; exit(d.include?("vars.CI_NIGHTLY == '"'"'on'"'"'") && d.include?("default_branch") ? 0 : 1)' && ok "decide: exige CI_NIGHTLY=on y rama por defecto" || ko "decide sin CI_NIGHTLY"
rb 'j=YAML.load_file(ARGV[0])["jobs"]; dep=->(id,seen=[]){ return true if id=="decide"; return false if seen.include?(id); Array(j[id]["needs"]).any?{|n| dep.(n,seen+[id])} }; bad=j.keys.reject{|id| dep.(id)}; (puts "sin depender de decide: #{bad.join(",")}"; exit 1) unless bad.empty?' && ok "todo job depende de decide (omitidos sin CI_NIGHTLY)" || ko "jobs que no dependen de decide"
! grep -q 'secrets\.' "$F" && ok "sin secretos" || ko "usa secretos"
! grep -v '^\s*#' "$F" | grep -qi 'staging' && ok "sin referencias a staging fuera de comentarios (no hay e2e contra staging)" || ko "menciona staging"
# B-3/B-2 (api): el nocturno prueba SIEMPRE en x64 (produccion = Fargate x86_64) aunque CI_ARM=on, sin depender de d-14: el job rspec pasa runner_arch=x64 y
# rspec.yml declara ese input (si no lo declarase, pasarlo seria un error de validacion del workflow). El bloque del input es identico, byte a byte, al de d-14 para que la fusion sea trivial.
rb 'w=YAML.load_file(ARGV[0])["jobs"]["rspec"]["with"] || {}; exit(w["runner_arch"] == "x64" ? 0 : 1)' && ok "rspec (nocturno): runner_arch=x64" || ko "rspec (nocturno) sin runner_arch=x64"
RS=$(dirname "$F")/rspec.yml
ruby -ryaml -e 'i=YAML.load_file(ARGV[0])[true]["workflow_call"]["inputs"]; exit((i.key?("runner_arch") && i.key?("ref")) ? 0 : 1)' "$RS" && ok "rspec.yml declara los inputs runner_arch y ref" || ko "rspec.yml sin input runner_arch o ref"
# el encabezado no promete lo que el grafo no hace: audit depende de decide, asi que una noche sin commits omite suite y audit
! grep -q 'aparecen sin que haya commits' "$F" && grep -q 'una noche sin commits omite ambos' "$F" && ok "encabezado: audit se omite en noches sin commits (texto honesto)" || ko "encabezado promete audit sin commits"
grep -q "cron:" "$F" && ok "tiene cron" || ko "sin cron"
exit $FAIL
