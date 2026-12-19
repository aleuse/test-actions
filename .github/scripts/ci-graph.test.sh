#!/usr/bin/env bash
# Grafo de workflows (sin red): fija propiedades que ninguna otra prueba cubría (revisión independiente de la integración api, NB-2 y NB-5).
#  1. Todo job cuyo `if` lee `needs.X` declara `needs: X` (quitar `needs: plan` de lint dejaría `if` leyendo un contexto inexistente => job SIEMPRE omitido
#     => un check requerido «verde» sin correr; solo actionlint lo veía).
#  1b. Lo mismo para los `if` de cada paso (steps[].if) y `ci-gate` depende de todos los demás jobs de ci.yml.
#  2. Selector ARM (D-14) en ci.yml: `lint` y `security` usan EXACTAMENTE la expresión del selector; `static`, `docs_drift`, `contract-manifest`, `plan` y
#     `ci-gate` van fijos en ubuntu-24.04. Decisión: `static` (D-11) queda en x64: es autocontenido (no consume artefactos), agrupa lint+security+docs_drift+
#     contract-manifest y D-14 dejó docs_drift/contract-manifest en x64; moverlo exige medir libvips/7-Zip/pgvector en ARM. Cambiarlo es decisión del dueño y obliga a
#     cambiar ESTA prueba a propósito (no regresión silenciosa).
# Uso (desde la raíz del repo): bash .github/scripts/ci-graph.test.sh [directorio_de_workflows]
set -uo pipefail
W=${1:-.github/workflows}
ruby -ryaml -e '
fail = 0; n = 0
bad = ->(m) { fail = 1; puts "FAIL #{m}" }
ok  = ->(m) { n += 1; puts "ok   - #{m}" }
Dir.glob(File.join(ARGV[0], "*.yml")).sort.each do |f|
  y = YAML.load_file(f); b = File.basename(f)
  (y["jobs"] || {}).each do |id, j|
    # `if` del job Y de cada paso (ci-gate tiene 3 pasos que leen needs.plan; con `needs` roto serían siempre falsos/vacíos)
    ifs = [j["if"]] + Array(j["steps"]).map { |st| st["if"] }
    refs = ifs.map(&:to_s).flat_map { |t| t.scan(/needs\.([A-Za-z0-9_-]+)/).flatten }.uniq
    needs = Array(j["needs"]).map(&:to_s)
    refs.each { |r| needs.include?(r) ? ok.("#{b}:#{id} declara needs: #{r} (su if lo lee)") : bad.("#{b}:#{id} lee needs.#{r} en el if pero no declara needs: #{r}") }
  end
end
y = YAML.load_file(File.join(ARGV[0], "ci.yml"))["jobs"]
sel = "${{ vars.CI_ARM == '"'"'on'"'"' && '"'"'ubuntu-24.04-arm'"'"' || '"'"'ubuntu-24.04'"'"' }}"
%w[lint security].each { |id| (y.dig(id, "runs-on") == sel) ? ok.("ci.yml:#{id} usa el selector ARM") : bad.("ci.yml:#{id} runs-on != selector ARM: #{y.dig(id, "runs-on").inspect}") }
%w[plan static docs_drift contract-manifest ci-gate].each { |id| (y.dig(id, "runs-on") == "ubuntu-24.04") ? ok.("ci.yml:#{id} fijo en ubuntu-24.04 (x64)") : bad.("ci.yml:#{id} runs-on != ubuntu-24.04: #{y.dig(id, "runs-on").inspect}") }
# Workflows reutilizables: un workflow llamado NO puede pedir más permisos que su llamador (si no => startup_failure aunque el paso no corra en ese evento).
# Se recorren TODOS los `uses: ./.github/workflows/X.yml` de cualquier workflow (también futuros): permisos efectivos del job llamador (los suyos o, si no
# declara, los del workflow) deben cubrir lo que pide el llamado (nivel superior + cada job; `write` cubre `read`).
lvl = { "none" => 0, "read" => 1, "write" => 2 }
eff = lambda do |h|
  return {} unless h.is_a?(Hash)
  h.transform_values { |v| lvl.fetch(v.to_s, 2) }
end
Dir.glob(File.join(ARGV[0], "*.yml")).sort.each do |f|
  cy = YAML.load_file(f); cb = File.basename(f)
  (cy["jobs"] || {}).each do |id, j|
    u = j["uses"].to_s
    next unless u.start_with?("./.github/workflows/")
    target = File.join(ARGV[0], File.basename(u))
    unless File.exist?(target) then bad.("#{cb}:#{id} llama a #{u} que no existe"); next end
    cd = YAML.load_file(target)
    asked = {}
    ([cd["permissions"]] + (cd["jobs"] || {}).values.map { |tj| tj["permissions"] }).each { |h| eff.(h).each { |k, v| asked[k] = [asked[k].to_i, v].max } }
    have = j.key?("permissions") ? eff.(j["permissions"]) : eff.(cy["permissions"])
    missing = asked.select { |k, v| have.fetch(k, 0) < v }.keys
    missing.empty? ? ok.("#{cb}:#{id} cubre los permisos de #{File.basename(u)} (#{asked.keys.sort.join(",")})") : bad.("#{cb}:#{id} llama a #{File.basename(u)} que pide #{missing.sort.join(",")} y el llamador no lo concede (startup_failure)")
  end
end
# ci-gate agrega el veredicto: debe depender de TODOS los demás jobs de ci.yml (si no, un job nuevo/omitido por error no cuenta en el veredicto)
others = y.keys - ["ci-gate"]; gn = Array(y.dig("ci-gate", "needs")).map(&:to_s)
(others - gn).empty? && (gn - others).empty? ? ok.("ci-gate needs = todos los demás jobs (#{others.sort.join(",")})") : bad.("ci-gate needs != resto de jobs: faltan #{(others - gn).inspect}, sobran #{(gn - others).inspect}")
puts "-- #{n} ok, #{fail == 0 ? "0 fallos" : "HAY FALLOS"}"
exit fail' "$W"
