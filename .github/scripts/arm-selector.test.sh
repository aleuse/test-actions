#!/usr/bin/env bash
# D-14 (os): el selector de arquitectura vive en el job `changes` (se decide UNA vez: build-tests y los 8 shards deben compartir arquitectura).
# Prueba: (1) tabla de verdad del paso `arch` (CI_ARM x runner_arch, 16 combinaciones); (2) los 6 jobs movidos usan exactamente
# `needs.changes.outputs.arm` y dependen de `changes`; build, ratchet, ci-summary, changes y los deploys no se mueven; (3) con runner_arch
# explícito una corrida sobre develop* NO despliega (y sin él sí, como hoy). Sin red. Uso (desde la raíz del repo): bash <este>
set -uo pipefail
F=.github/workflows/ci.yml
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FAIL=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; FAIL=1; }
step() { ruby -ryaml -e 'st=YAML.load_file(ARGV[0])["jobs"]["changes"]["steps"].find{|s| s["id"]==ARGV[1]}; puts st["run"]' "$F" "$1"; }
step arch > "$T/arch.sh"; step filter > "$T/filter.sh"
bad=0
for ci in "" off on; do for in in "" x64 arm64; do
  o="$T/o"; : > "$o"; env -i PATH="$PATH" GITHUB_OUTPUT="$o" RUNNER_ARCH_INPUT="$in" CI_ARM="$ci" bash "$T/arch.sh" >/dev/null
  want=false; { [ "$in" = arm64 ] || { [ "$in" != x64 ] && [ "$ci" = on ]; }; } && want=true
  [ "$(cat "$o")" = "arm=$want" ] || { bad=1; echo "  CI_ARM='$ci' runner_arch='$in' -> $(cat "$o") (esperado arm=$want)"; }
done; done
[ $bad = 0 ] && ok "paso arch: 9 combinaciones (sin variable ni input => arm=false)" || ko "paso arch"
EXPR="\${{ needs.changes.outputs.arm == 'true' && 'ubuntu-24.04-arm' || 'ubuntu-24.04' }}"
moved=$(ruby -ryaml -e 'y=YAML.load_file(ARGV[0])["jobs"]; y.each{|id,j| puts "#{id}|#{j["runs-on"]}|#{Array(j["needs"]).include?("changes")}" if j["runs-on"].to_s.include?("outputs.arm")}' "$F" | sort)
want=$(for j in build-tests lint migrations security static test test-from-artifact test-integration test-integration-6; do echo "$j|$EXPR|true"; done | sort)
[ "$moved" = "$want" ] && ok "movidos exactamente: lint security static test test-from-artifact (T-11) build-tests test-integration test-integration-6 migrations (con needs: changes)" || { ko "jobs movidos"; echo "$moved"; }
for j in build changes ratchet ci-summary; do
  r=$(ruby -ryaml -e 'puts YAML.load_file(ARGV[0])["jobs"][ARGV[1]]["runs-on"]' "$F" "$j"); case "$j:$r" in build:ubuntu-24.04-arm | changes:ubuntu-24.04 | ratchet:ubuntu-24.04 | ci-summary:ubuntu-24.04) ok "$j no se mueve ($r)" ;; *) ko "$j runs-on=$r" ;; esac
done
fl() { local o="$T/f"; : > "$o"; env -i PATH="$PATH" GITHUB_OUTPUT="$o" EVENT=workflow_dispatch REF=refs/heads/develop AUTO_DEPLOY=true BEFORE= PR_HEAD_REPO= THIS_REPO=o/r RUNNER_ARCH_INPUT="$1" bash "$T/filter.sh" >/dev/null 2>&1; grep '^deploy=' "$o"; }
[ "$(fl '')" = deploy=true ] && ok "dispatch en develop sin runner_arch: deploy=true (como hoy)" || ko "dispatch sin runner_arch"
[ "$(fl arm64)" = deploy=false ] && [ "$(fl x64)" = deploy=false ] && ok "dispatch en develop con runner_arch: deploy=false" || ko "dispatch con runner_arch despliega"
ruby -ryaml -e 'i=YAML.load_file(ARGV[0])[true]["workflow_dispatch"]["inputs"]; exit(i["runner_arch"]["default"]=="" ? 0 : 1)' "$F" && ok "runner_arch por defecto vacío" || ko "runner_arch por defecto"
# sandbox: los checkouts de los repos hermanos admiten repos alternativos por variable; sin ella, los de siempre
n=$(grep -c "repository: \${{ vars.AIOS_\(GATEWAY\|AGENTS\)_REPO || 'Standar-ai/standar-\(ai-gateway\|agents\)' }}" "$F"); r=$(grep -c "repository: Standar-ai/" "$F")
[ "$n" = 17 ] && [ "$r" = 0 ] && ok "17 checkouts de gateway/agents (15 + 2 de test-from-artifact, T-11) con repo alternativo por variable (AIOS_GATEWAY_REPO / AIOS_AGENTS_REPO), por defecto los reales" || ko "checkouts de hermanos ($n parametrizados, $r literales)"
# T-11: el artefacto de build-tests solo lo consume un job de la MISMA arquitectura: mismo selector, y verificacion ELF en ejecucion.
ruby -ryaml -e 'j=YAML.load_file(ARGV[0])["jobs"]; v=j["test-from-artifact"]; exit(v && v["runs-on"]==j["build-tests"]["runs-on"] && v["needs"].sort==%w[build-tests changes] ? 0 : 1)' "$F" && ok "test-from-artifact usa el runs-on de build-tests y depende de el" || ko "test-from-artifact: arquitectura distinta de la de build-tests"
for a in x86_64:arm64 aarch64:x64; do
  host=${a%%:*}; art=${a##*:}; o="$T/art-$art"; mkdir -p "$o"
  case $art in x64) m='\x3e';; arm64) m='\xb7';; esac
  { printf '\x7fELF\x02\x01\x01\x00'; printf '\x00%.0s' 1 2 3 4 5 6 7 8; printf '\x03\x00'; printf "$m\\x00"; } > "$o/exe"; chmod +x "$o/exe"
  echo "$o/Cargo.toml $o/exe" > "$o/exes.txt"
  same=$([ "$art" = arm64 ] && echo aarch64 || echo x86_64)
  T11_HOST_ARCH=$same bash scripts/ci/artifact-run.sh verify "$o/exes.txt" >/dev/null 2>&1 && ok "control: artefacto $art en runner $same (misma arquitectura) pasa" || ko "control: artefacto $art en runner $same debe pasar"
  T11_HOST_ARCH=$host bash scripts/ci/artifact-run.sh verify "$o/exes.txt" >/dev/null 2>&1 && ko "artefacto $art en runner $host debe rechazarse" || ok "artefacto $art en runner $host se rechaza (falso verde de arquitectura)"
done
exit $FAIL
