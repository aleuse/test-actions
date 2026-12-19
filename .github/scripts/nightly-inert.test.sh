#!/usr/bin/env bash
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
grep -q "cron:" "$F" && ok "tiene cron" || ko "sin cron"
exit $FAIL
