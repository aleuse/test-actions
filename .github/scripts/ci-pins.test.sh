#!/usr/bin/env bash
# D-14 (api): pines que protegen «arm = x64 donde importa» y «apagado = idéntico». Sin red. Uso (raíz del repo): bash .github/scripts/ci-pins.test.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
FAIL=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; FAIL=1; }
# 1) la suite que habilita el despliegue corre en x64 (producción = Fargate x86_64) aunque CI_ARM=on
v=$(ruby -ryaml -e 'y=YAML.load_file(".github/workflows/deploy.yml"); puts((y["jobs"]["test"]["with"]||{})["runner_arch"].inspect)')
[ "$v" = '"x64"' ] && ok "deploy.yml: job test fija runner_arch=x64" || ko "deploy.yml: job test fija runner_arch=x64 (real: $v)"
u=$(ruby -ryaml -e 'y=YAML.load_file(".github/workflows/deploy.yml"); puts y["jobs"]["test"]["uses"]')
[ "$u" = ./.github/workflows/rspec.yml ] && ok "deploy.yml: test llama a rspec.yml" || ko "deploy.yml: test llama a rspec.yml ($u)"
# 2) cache de RuboCop por arquitectura (x64 conserva la clave de hoy; arm64 añade -arm64)
k=$(ruby -ryaml -e 'y=YAML.load_file(".github/workflows/ci.yml"); y["jobs"]["lint"]["steps"].each{|s| puts s["with"]["key"] if s["with"] && s["with"]["key"].to_s.include?("rubocop")}')
grep -q "runner.arch == 'ARM64' && '-arm64' || ''" <<<"$k" && ok "ci.yml lint: clave de caché de RuboCop distingue arm64" || ko "ci.yml lint: clave de caché de RuboCop sin arquitectura"
grep -q 'rubocop-${{ runner.os }}${{ runner.arch' <<<"$k" && ok "ci.yml lint: la clave x64 conserva el prefijo de siempre" || ko "ci.yml lint: prefijo de clave"
r=$(ruby -ryaml -e 'y=YAML.load_file(".github/workflows/ci.yml"); y["jobs"]["lint"]["steps"].each{|s| puts s["with"]["restore-keys"] if s["with"] && s["with"]["restore-keys"]}')
grep -q "runner.arch == 'ARM64'" <<<"$r" && ok "ci.yml lint: restore-keys también por arquitectura" || ko "ci.yml lint: restore-keys sin arquitectura"
exit $FAIL
