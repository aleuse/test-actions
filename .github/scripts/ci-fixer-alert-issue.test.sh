#!/usr/bin/env bash
# Tests for ci-fixer-alert-issue.sh (sandbox stand-in for the product "CI alert" step) with a fake gh.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SUT="$HERE/ci-fixer-alert-issue.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
cat > "$T/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG"
if [ -n "${FAKE_FAIL:-}" ]; then case " $* " in *" $FAKE_FAIL "*) echo "boom" >&2; exit 1 ;; esac; fi
case "$1 $2" in
  "issue list") printf '%s' "${FAKE_ISSUES:-[]}" ;;
  "issue view") if [ -n "${FAKE_VIEW:-}" ]; then printf '%s' "$FAKE_VIEW"; else printf '{"body":"","comments":[]}'; fi ;;
  "issue create") echo "https://github.com/o/r/issues/31" ;;
esac
exit 0
FAKE
chmod +x "$T/gh"
BASE_ENV=(GH_BIN="$T/gh" FAKE_LOG="$T/calls" REPO=o/r WORKFLOW_NAME="Synthetic nightly" RUN_ID=123)
run() { local want=$1 name=$2; shift 2; : > "$T/calls"
  env -i PATH="$PATH" "${BASE_ENV[@]}" "$@" bash "$SUT" > "$T/out" 2>&1; local rc=$?
  if [ "$rc" = "$want" ]; then echo "ok   - $name"; pass=$((pass+1)); else echo "FAIL - $name (rc=$rc want=$want)"; sed 's/^/       /' "$T/out"; fail=$((fail+1)); fi; }
has() { if grep -q -- "$1" "$T/calls"; then echo "ok   -   called: $1"; pass=$((pass+1)); else echo "FAIL -   expected call: $1"; fail=$((fail+1)); fi; }
hasnt() { if grep -q -- "$1" "$T/calls"; then echo "FAIL -   unexpected call: $1"; fail=$((fail+1)); else echo "ok   -   not called: $1"; pass=$((pass+1)); fi; }
out_has() { if grep -qx -- "$1" "$T/out"; then echo "ok   -   output: $1"; pass=$((pass+1)); else echo "FAIL -   output lacks: $1"; fail=$((fail+1)); fi; }

run 0 "no open issue: creates one and prints issue=<n>"; has "issue create"; has "label create ci-alert"; out_has "issue=31"
run 0 "open issue with the same title: reuses it and comments" FAKE_ISSUES='[{"number":12,"title":"[ci-alert] Synthetic nightly is red"}]'
hasnt "issue create"; has "issue comment 12"; out_has "issue=12"
run 0 "issue for ANOTHER workflow is not reused" FAKE_ISSUES='[{"number":12,"title":"[ci-alert] Other is red"}]'; has "issue create"; out_has "issue=31"
run 0 "run already recorded: no second comment" FAKE_ISSUES='[{"number":12,"title":"[ci-alert] Synthetic nightly is red"}]' FAKE_VIEW='{"body":"","comments":[{"body":"run/123"}]}'
hasnt "issue comment"; out_has "issue=12"
run 1 "gh issue list fails -> rc 1, nothing created" FAKE_FAIL=list; hasnt "issue create"
run 1 "gh issue create fails -> rc 1" FAKE_FAIL=create
for bad in REPO=nope REPO= RUN_ID=x RUN_ID= WORKFLOW_NAME=; do run 2 "invalid input $bad" "$bad"; hasnt "issue list"; done
echo "---"; echo "alert-issue tests: $pass ok, $fail fail"; [ "$fail" = 0 ]
