#!/usr/bin/env bash
# Pruebas de scripts/ci/ci-local-steps.py con un workflow sintetico (aislamiento de outputs, steps sin outputs, if:, env). EXIT 0 = verde.
# Necesita python3 con PyYAML; si no esta, usa la imagen del oraculo local si existe (podman); si tampoco, SALTA con aviso visible.
set -uo pipefail
cd "$(dirname "$0")/../.."
PY=(python3)
python3 -c 'import yaml' 2>/dev/null || {
  img=$(podman images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | grep '^localhost/aios-ci-local-runner:' | head -1)
  if [ -n "$img" ]; then PY=(podman run --rm -e GITHUB_WORKSPACE -e RUNNER_TEMP -e CI_LOCAL_WORKFLOW -v "$PWD:/r" -w /r -v "${TMPDIR:-/tmp}:${TMPDIR:-/tmp}" "$img" python3)
  else echo "SKIP - test-ci-local-steps: falta PyYAML (pip install pyyaml)"; exit 0; fi; }
fail=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; fail=1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/cls.XXXXXX"); trap 'rm -rf "$T"' EXIT
cat > "$T/wf.yml" <<'Y'
env: { WF: wfval }
jobs:
  j:
    strategy: { matrix: { shard: [1, 2] } }
    services: { postgres: { image: "pg:${{ github.run_id }}", env: { POSTGRES_PASSWORD: "pw${{ github.run_id }}x" } } }
    env: { JOBV: "job-${{ matrix.shard }}" }
    steps:
      - id: a
        run: |
          echo "leaked=sentinel" >> "$GITHUB_OUTPUT"
          echo "FROM_A=1" >> "$GITHUB_ENV"
      - id: cache
        uses: some/cache@v1
      - id: b
        run: |
          echo "b_sees_cache_hit=[${{ steps.cache.outputs.cache-hit }}]" > "$RUNNER_TEMP/b.txt"
          echo "b_sees_a=[${{ steps.a.outputs.leaked }}]" >> "$RUNNER_TEMP/b.txt"
          echo "only_b=1" >> "$GITHUB_OUTPUT"
          echo "$WF $JOBV $FROM_A ${{ matrix.shard }}" >> "$RUNNER_TEMP/b.txt"
      - id: c
        run: |
          echo "c_sees_b=[${{ steps.b.outputs.only_b }}] c_sees_leak_in_b=[${{ steps.b.outputs.leaked }}] c_unknown=[${{ steps.zzz.outputs.x }}]" > "$RUNNER_TEMP/c.txt"
      - name: falla pero continua
        continue-on-error: true
        run: exit 3
      - name: solo si fallo
        if: failure()
        run: echo corre > "$RUNNER_TEMP/failure.txt"
      - name: siempre
        if: always()
        run: echo corre > "$RUNNER_TEMP/always.txt"
Y
export GITHUB_WORKSPACE=$T/ws RUNNER_TEMP=$T/tmp CI_LOCAL_WORKFLOW=$T/wf.yml; mkdir -p "$GITHUB_WORKSPACE" "$RUNNER_TEMP"
"${PY[@]}" scripts/ci/ci-local-steps.py run --job j --matrix shard=2 > "$T/out.txt" 2>&1; rc=$?
[ "$rc" = 0 ] && ok "run: workflow sintetico rc 0 (steps sin outputs no dan KeyError)" || { ko "run rc=$rc"; tail -5 "$T/out.txt"; }
grep -q 'b_sees_cache_hit=\[\]' "$T/tmp/b.txt" && ok "steps.cache.outputs.cache-hit de un paso uses -> vacio" || ko "cache-hit vacio ($(cat "$T/tmp/b.txt" 2>&1))"
grep -q 'b_sees_a=\[sentinel\]' "$T/tmp/b.txt" && ok "outputs del paso a visibles por id (steps.a.outputs.leaked)" || ko "outputs por id"
grep -q 'c_sees_b=\[1\] c_sees_leak_in_b=\[\]' "$T/tmp/c.txt" && ok "outputs aislados por step id: el output de a no aparece en b" || ko "aislamiento de outputs ($(cat "$T/tmp/c.txt" 2>&1))"
grep -q 'c_unknown=\[\]' "$T/tmp/c.txt" && ok "step id inexistente -> vacio" || ko "step id inexistente"
grep -q 'wfval job-2 1 2' "$T/tmp/b.txt" && ok "env de workflow/job, GITHUB_ENV y matrix" || ko "env/matrix ($(cat "$T/tmp/b.txt"))"
[ ! -f "$T/tmp/failure.txt" ] && [ -f "$T/tmp/always.txt" ] && ok "continue-on-error no marca fallo; if: always() corre; if: failure() no" || ko "if/continue-on-error"
"${PY[@]}" scripts/ci/ci-local-steps.py service --job j --name postgres | grep -q 'env.POSTGRES_PASSWORD=pw9000000001x' && ok "service: resuelve expresiones" || ko "service"
[ "$("${PY[@]}" scripts/ci/ci-local-steps.py matrix --job j --key shard | tr '\n' ' ')" = "1 2 " ] && ok "matrix: valores" || ko "matrix"
exit $fail
