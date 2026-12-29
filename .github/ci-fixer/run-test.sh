#!/usr/bin/env bash
# The ONLY program the CI fixer agent may run: one `cargo test` inside a locked-down container.
#   usage: run-test.sh -p <package> [--test <name>] [<filter>]      (each value matches [A-Za-z0-9_][A-Za-z0-9_:.-]*)
# It runs `cargo test --locked --offline -p <package> [--test <name>] [<filter>]` and nothing else; every other argument is rejected (rc 2).
# The agent has no shell, so the container is the whole attack surface of the code it (or a test it wrote) executes:
#   - no network (--network none), no capabilities, no-new-privileges, non-root uid, read-only root filesystem, pid/memory/cpu limits, a time limit;
#   - an EMPTY environment (--env-file /dev/null plus a short explicit list): no token, no credential of the job reaches the process;
#   - mounted: the workspace (read-write), the pre-fetched cargo home (read-only), the toolchain and system directories (read-only) and a build
#     cache directory. NOT mounted: the home directory, the container socket, the host /proc, the job's temp files (the failed log included).
# This copy is installed by the workflow from the DEFAULT branch into a directory outside the workspace (never the failed commit) together with
# `sysroot` (toolchain path), `cargo-home` (dependencies fetched by a step that has no secrets and no agent) and `target`. Constants live here, not in
# the environment: the caller environment is not trusted. CI_FIXER_DOCKER is a test seam only (the agent cannot set it: its command must start with this script).
# Tests that need services (Postgres, object store) cannot run here (no network); the agent declares "needs services" and the CI of the pull request checks them.
# rc: the test rc (124 = time limit) . 2 invalid usage or environment. Test: ci-fixer-run-test.test.sh
set -uo pipefail
export LC_ALL=C
D=$(cd "$(dirname "$0")" && pwd -P)
DOCKER=${CI_FIXER_DOCKER:-docker}
IMAGE=ci-fixer-sandbox:local
LIMIT_SECONDS=1200
usage() { echo "usage: run-test.sh -p <package> [--test <name>] [<filter>]" >&2; exit 2; }
re='^[A-Za-z0-9_][A-Za-z0-9_:.-]*$'
ok() { [[ "$1" =~ $re ]] && [ "${#1}" -le 200 ]; }
[ "${1:-}" = "-p" ] && [ $# -ge 2 ] || usage
ok "$2" || usage
pkg=$2; shift 2
tname=""; filter=""
if [ "${1:-}" = "--test" ]; then [ $# -ge 2 ] && ok "$2" || usage; tname=$2; shift 2; fi
if [ $# -ge 1 ]; then ok "$1" || usage; filter=$1; shift; fi
[ $# -eq 0 ] || usage

WS=${GITHUB_WORKSPACE:-}
[ -n "$WS" ] && [ -d "$WS" ] && [[ "$WS" =~ ^/[A-Za-z0-9_./-]+$ ]] || { echo "run-test: GITHUB_WORKSPACE is not usable" >&2; exit 2; }
SYSROOT=$(head -n 1 "$D/sysroot" 2>/dev/null)
[[ "$SYSROOT" =~ ^/[A-Za-z0-9_./-]+$ ]] && [ -d "$SYSROOT" ] || { echo "run-test: the toolchain path is not configured" >&2; exit 2; }
[ -d "$D/cargo-home" ] && [ -d "$D/target" ] || { echo "run-test: the sandbox is not prepared (cargo-home, target)" >&2; exit 2; }
"$DOCKER" image inspect "$IMAGE" >/dev/null 2>&1 || { echo "run-test: sandbox image $IMAGE is missing (the setup step creates it)" >&2; exit 2; }

cmd=("$SYSROOT/bin/cargo" test --locked --offline -p "$pkg")
[ -z "$tname" ] || cmd+=(--test "$tname")
[ -z "$filter" ] || cmd+=("$filter")
NAME="ci-fixer-test-$$-$(date +%s)"
run=("$DOCKER" run --rm --name "$NAME" --network none --cap-drop ALL --security-opt no-new-privileges
  --pids-limit 1024 --memory 8g --memory-swap 8g --cpus 4 --user "$(id -u):$(id -g)" --read-only --tmpfs /tmp:rw,exec,size=1g,mode=1777
  --env-file /dev/null -e PATH="$SYSROOT/bin:/usr/bin:/bin" -e HOME=/tmp/home -e CARGO_HOME=/cargo-home -e CARGO_TARGET_DIR=/target
  -e CARGO_INCREMENTAL=0 -e CARGO_NET_OFFLINE=true -e RUST_BACKTRACE=1 -e RUST_TEST_NOCAPTURE=1 -w /work
  -v "$WS:/work:rw" -v "$D/cargo-home:/cargo-home:ro" -v "$D/target:/target:rw" -v "$SYSROOT:$SYSROOT:ro"
  -v /usr:/usr:ro -v /etc/alternatives:/etc/alternatives:ro -v /etc/ld.so.cache:/etc/ld.so.cache:ro
  "$IMAGE" "${cmd[@]}")
trap '"$DOCKER" kill "$NAME" >/dev/null 2>&1 || true' EXIT
timeout -k 15 "$LIMIT_SECONDS" "${run[@]}" 2>&1 | tail -c 20000
rc=${PIPESTATUS[0]}
echo "run-test rc=$rc"
exit "$rc"
