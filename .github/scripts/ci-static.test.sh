#!/usr/bin/env bash
# D-11 + T-06: pruebas del job fusionado `static` (apagado por defecto). Sin red ni contenedores.
# Paridad de veredicto ESTRUCTURAL: los `run` de lint, security, docs_drift y contract-manifest aparecen byte a byte en `static`, en el orden T-06
# (contract-manifest, docs_drift, lint, security), sin continue-on-error; el modo por defecto no cambia; el veredicto no toma «omitido» por éxito.
# La paridad por INYECCION de fallos (contenedor) la hace devx (inject-parity.sh de D-11, fuera del repo).
# Uso: BASE_REF=origin/agent/ci-fase1-api bash .github/scripts/ci-static.test.sh
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd); cd "$SD/../.." || exit 2
F=.github/workflows/ci.yml; PASS=0; FAIL=0
ck() { if eval "$2"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1"; fi; }
ruby -ryaml -e '
y = YAML.load_file(ARGV[0]); j = y["jobs"]; st = j["static"]
abort "no hay job static" unless st
fail = []
ord = {}
%w[docs_drift contract-manifest lint security].each do |id|
  runs = j[id]["steps"].select { |s| s["run"] }.map { |s| s["run"] }
  idx = runs.map { |r| st["steps"].index { |s| s["run"] == r } }
  fail << "#{id}: run ausente en static" if idx.any?(&:nil?)
  fail << "#{id}: orden interno cambiado" unless idx == idx.compact.sort
  ord[id] = idx.compact
  # mismas variables de entorno de los pasos con env propio
  j[id]["steps"].each do |s|
    next unless s["run"] && s["env"]
    t = st["steps"].find { |x| x["run"] == s["run"] }
    fail << "#{id}: env distinto en #{s["name"]}" if t && t["env"] != s["env"]
  end
  # las variables de job de los originales deben estar en static
  (j[id]["env"] || {}).each { |k, v| fail << "#{id}: env de job #{k} ausente/distinto en static" unless (st["env"] || {})[k] == v }
end
fail << "orden T-06: contract-manifest < docs_drift < lint < security" unless ord["contract-manifest"].max < ord["docs_drift"].min && ord["docs_drift"].max < ord["lint"].min && ord["lint"].max < ord["security"].min
fail << "static usa continue-on-error" if st["steps"].any? { |s| s.key?("continue-on-error") } || st.key?("continue-on-error")
fail << "static sin servicio postgres" unless st.dig("services", "postgres", "image") == j["docs_drift"].dig("services", "postgres", "image")
fail << "static sin timeout" unless st["timeout-minutes"].to_i >= 10
fail << "static debe llamarse static" unless st["name"] == "static"
# nombres de los cuatro jobs intactos (checks requeridos de main: lint, security, docs_drift)
%w[lint security docs_drift contract-manifest].each { |id| fail << "#{id}: job con nombre cambiado" if j[id]["name"] && j[id]["name"] != id }
%w[lint security docs_drift contract-manifest].each { |id| fail << "#{id}: falta la guarda CI_STATIC" unless j[id]["if"].to_s.include?("vars.CI_STATIC != '"'"'on'"'"'") }
fail << "static sin guarda CI_STATIC==on" unless st["if"].to_s.include?("vars.CI_STATIC == '"'"'on'"'"'")
fail << "ci-gate no depende de static" unless j["ci-gate"]["needs"].include?("static")
puts fail; exit(fail.empty? ? 0 : 1)' $F > /tmp/ci-static.$$.out 2>&1; rc=$?
if [ $rc -eq 0 ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL estructura de static:"; cat /tmp/ci-static.$$.out; fi; rm -f /tmp/ci-static.$$.out
# Por defecto (CI_STATIC sin definir) el veredicto exige los 4 jobs; con on exige static; un omitido nunca es éxito con run=true
ex() { env -i PATH="$PATH" "$@" bash .github/scripts/ci-static-expect.sh 2>/dev/null; }
S=success; K=skipped; X=failure
for cs in "" off ON true; do
  e=$([ -n "$cs" ] && echo CI_STATIC=$cs || echo A=1)
  ck "defecto($cs): los 4 en success -> sin extra" '[ "$(ex $e PLAN_RUN=true R_LINT=$S R_SECURITY=$S R_DOCS_DRIFT=$S R_CONTRACT=$S R_STATIC=$K)" = "extra=" ]'
  for who in LINT SECURITY DOCS_DRIFT CONTRACT; do
    for r in $K $X cancelled ""; do
      ck "defecto($cs): $who=$r -> rojo" '[ "$(ex $e PLAN_RUN=true R_LINT=$S R_SECURITY=$S R_DOCS_DRIFT=$S R_CONTRACT=$S R_STATIC=$K R_$who=$r)" = "extra=failure" ]'
    done
  done
done
ck "on: static success -> sin extra (los 4 omitidos)" '[ "$(ex CI_STATIC=on PLAN_RUN=true R_LINT=$K R_SECURITY=$K R_DOCS_DRIFT=$K R_CONTRACT=$K R_STATIC=$S)" = "extra=" ]'
for r in $K $X cancelled ""; do ck "on: static=$r -> rojo (aunque los 4 omitidos cuenten como éxito para GitHub)" '[ "$(ex CI_STATIC=on PLAN_RUN=true R_LINT=$K R_SECURITY=$K R_DOCS_DRIFT=$K R_CONTRACT=$K R_STATIC=$r)" = "extra=failure" ]'; done
for run in false "" draft; do ck "run=$run: no opina" '[ "$(ex CI_STATIC=on PLAN_RUN=$run R_STATIC=$K)" = "extra=" ] && [ "$(ex PLAN_RUN=$run R_LINT=$K)" = "extra=" ]'; done
# el veredicto de ci-gate integra el extra
ck "ci-gate: NEEDS_RESULTS incluye steps.static.outputs.extra" 'grep -q "NEEDS_RESULTS: \${{ join(needs.\*.result, .\ .) }} \${{ steps.static.outputs.extra }}" $F'
ck "ci-gate: head-state conoce a static" 'grep -E "^ *CI_CHECKS:" $F | grep -q "static,lint"'
echo "-- $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
