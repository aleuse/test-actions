#!/usr/bin/env bash
# Variante api de la canónica devx/tools/ci/arm/arm-selector.test.sh (sin caso ubuntu-latest): ver docs/ci.md «Copias canónicas y divergencias».
# D-14: tabla de verdad de TODAS las expresiones `runs-on` del repo que mencionan CI_ARM / runner_arch (sin red). Se evalúan con Ruby (los
# operadores &&, ||, ==, != de las expresiones de GitHub tienen aquí la misma semántica: null != 'x64' es true, null == 'on' es false).
# Propiedad: sin CI_ARM (o distinto de 'on') y sin runner_arch => ubuntu-24.04 (comportamiento de hoy); runner_arch gana a la variable.
# Uso (desde la raíz del repo): bash .github/scripts/arm-selector.test.sh [directorio_de_workflows]
set -uo pipefail
W=${1:-.github/workflows}
ruby -ryaml -e '
fail = 0; n = 0
Dir.glob(File.join(ARGV[0], "*.yml")).sort.each do |f|
  y = YAML.load_file(f)
  (y["jobs"] || {}).each do |id, j|
    r = j["runs-on"].to_s
    next unless r.include?("CI_ARM") || r.include?("runner_arch")
    expr = r[/\A\$\{\{\s*(.*?)\s*\}\}\z/m, 1] or (puts "FAIL #{f}:#{id}: runs-on no es una expresión simple: #{r}"; fail = 1; next)
    rb = expr.gsub("vars.CI_ARM", "ci_arm").gsub("inputs.runner_arch", "inp")
    jf = 0
    [nil, "", "off", "on"].each do |ci_arm|
      [nil, "", "x64", "arm64"].each do |inp|
        got = eval(rb)
        uin = r.include?("runner_arch"); uv = r.include?("CI_ARM")
        arm_expected = (uin && inp == "arm64") || (uv && !(uin && inp == "x64") && ci_arm == "on")
        want = arm_expected ? "ubuntu-24.04-arm" : "ubuntu-24.04"
        n += 1
        if got != want
          fail = 1; jf = 1; puts "FAIL #{File.basename(f)}:#{id} CI_ARM=#{ci_arm.inspect} runner_arch=#{inp.inspect}: #{got} != #{want}"
        end
      end
    end
    puts "ok   - #{File.basename(f)}:#{id} (16 combinaciones)" if jf == 0
  end
end
puts "-- #{n} combinaciones, #{fail == 0 ? "todas ok" : "hay fallos"}"
exit fail' "$W"
