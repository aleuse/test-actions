#!/usr/bin/env bash
# Prueba de arm-paired-run.sh con un `gh` de doble (sin red, sin GitHub). EXIT 0 = todo verde. Requiere bash, jq, python3.
set -uo pipefail
cd "$(dirname "$0")"; D=./arm-paired-run.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; mkdir "$T/bin"
FAIL=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; FAIL=1; }
# gh falso: repo público/privado por GH_PRIVATE; runs con jobs fijos; registra los comandos en $T/calls.
cat > "$T/bin/gh" <<'G'
#!/usr/bin/env bash
echo "gh $*" >> "$T/calls"
case "$*" in
  "repo view"*) echo "${GH_PRIVATE:-false}" ;;
  "run list"*) n=$(cat "$T/n" 2>/dev/null || echo 100); echo "$n" ;;
  "workflow run"*) echo $(( $(cat "$T/n" 2>/dev/null || echo 100) + 1 )) > "$T/n" ;;
  "run view"*) echo completed ;;
  "api"*"/jobs"*) arm=$([ $(( $(echo "$*" | sed -E 's/.*runs\/([0-9]+)\/jobs.*/\1/') % 2 )) = 0 ] && echo x || echo y)
     lab='["ubuntu-24.04"]'; [ "$arm" = y ] && lab='["ubuntu-24.04-arm"]'
     jq -nc --argjson l "$lab" '{name:"RSpec shard 1",conclusion:"success",started_at:"2026-12-18T10:00:00Z",completed_at:"2026-12-18T10:10:00Z",labels:$l}' ;;
  "api repos/"*"/runs/"*) echo "abcdef0123456789abcdef0123456789abcdef01" ;;
esac
G
chmod +x "$T/bin/gh"; export PATH="$T/bin:$PATH" T
out=$($D run Standar-ai/standar-api ci.yml main 2 --dry-run 2>&1); [ $? = 2 ] && grep -q NUNCA <<<"$out" && ok "se niega con un repo de Standar-ai" || ko "se niega con un repo de Standar-ai"
out=$(GH_PRIVATE=true $D run miorg/sandbox ci.yml main 2 --dry-run 2>&1); [ $? = 2 ] && grep -q privado <<<"$out" && ok "se niega con un repo privado" || ko "se niega con un repo privado"
out=$($D run miorg/sandbox ci.yml main 0 --dry-run 2>&1); [ $? = 2 ] && ok "K=0 rechazado" || ko "K=0 rechazado"
out=$($D run miorg/sandbox ci.yml main 3 --dry-run 2>&1); rc=$?
n=$(grep -c "runner_arch=" <<<"$out"); [ $rc = 0 ] && [ "$n" = 6 ] && ok "dry-run K=3: 6 lanzamientos y ninguno real" || ko "dry-run K=3 ($n lanzamientos, rc=$rc)"
grep -q "runner_arch=x64   (rep 1)" <<<"$out" && [ "$(grep 'runner_arch=' <<<"$out" | sed -n 3p | grep -c 'arm64')" = 1 ] && ok "orden alternado por repetición" || ko "orden alternado"
! grep -q "workflow run" "$T/calls" && ok "dry-run no llamó a gh workflow run" || ko "dry-run llamó a gh workflow run"
out=$($D collect miorg/sandbox "$T/runs.json" 101:x64:1 102:arm64:1 2>&1); rc=$?
[ $rc = 0 ] && [ "$(jq 'length' "$T/runs.json")" = 2 ] && [ "$(jq -r '.[1].arch' "$T/runs.json")" = arm64 ] && [ "$(jq -r '.[0].head_sha|length' "$T/runs.json")" = 40 ] && ok "collect arma runs.json (2 corridas, sha, arch)" || { ko "collect ($rc) $out"; }
jq -e ".[0].jobs[0].labels[0]==\"ubuntu-24.04-arm\"" "$T/runs.json" >/dev/null && ok "collect conserva las etiquetas de runner" || ko "collect etiquetas"
rm -f "$T/n"; ARM_POLL_S=1 ARM_DISPATCH_WAIT_S=10 $D run miorg/sandbox ci.yml main 1 --out "$T/o" >/dev/null 2>&1
[ "$(jq length "$T/o/runs.json" 2>/dev/null)" = 2 ] && [ "$(jq -r '[.[].arch]|join(",")' "$T/o/runs.json")" = "x64,arm64" ] && grep -q "corridas pareadas" "$T/o/report.md" && ok "run K=1 extremo a extremo con gh falso: lanza, espera, colecta, informa" || ko "run K=1 extremo a extremo"
exit $FAIL
