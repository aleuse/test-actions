#!/usr/bin/env bash
# Tests for ci-fixer-dispatch.sh using a fake `gh` (injected through GH_BIN). No network, no real repo.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SUT="$HERE/ci-fixer-dispatch.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; fail=0

# Fake gh: logs every call to $T/calls; answers from FAKE_* env; FAKE_FAIL=<word> makes any call containing the word fail.
cat > "$T/gh" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG"
if [ -n "${FAKE_FAIL:-}" ]; then case " $* " in *" $FAKE_FAIL "*) echo "boom" >&2; exit 1 ;; esac; fi
case "$1 $2" in
  "pr list") printf '%s' "${FAKE_PRS:-[]}" ;;
  "run list") printf '%s' "${FAKE_RUNS:-[]}" ;;
  "issue view") if [ -n "${FAKE_ISSUE:-}" ]; then printf '%s' "$FAKE_ISSUE"; else printf '{"labels":[]}'; fi ;;
esac
exit 0
FAKE
chmod +x "$T/gh"

BASE_ENV=(GH_BIN="$T/gh" FAKE_LOG="$T/calls" REPO=o/r ISSUE=7 WORKFLOW_NAME="Synthetic nightly" RUN_ID=123 HEAD_SHA=abcdef1234567 HEAD_BRANCH=main)

run() { # run <expected-rc> <name> [VAR=val ...]; leaves stdout+stderr in $T/out and calls in $T/calls
  local want=$1 name=$2; shift 2
  : > "$T/calls"
  env -i PATH="$PATH" "${BASE_ENV[@]}" "$@" bash "$SUT" > "$T/out" 2>&1; local rc=$?
  if [ "$rc" = "$want" ]; then echo "ok   - $name"; pass=$((pass+1)); else echo "FAIL - $name (rc=$rc want=$want)"; sed 's/^/       /' "$T/out"; fail=$((fail+1)); fi
}
has() { if grep -q -- "$1" "$T/calls"; then echo "ok   -   called: $1"; pass=$((pass+1)); else echo "FAIL -   expected call: $1"; fail=$((fail+1)); fi; }
hasnt() { if grep -q -- "$1" "$T/calls"; then echo "FAIL -   unexpected call: $1"; fail=$((fail+1)); else echo "ok   -   not called: $1"; pass=$((pass+1)); fi; }

# --- no-dispatch branches
run 0 "head branch claude/* does not dispatch" HEAD_BRANCH=claude/ci-fix-3; hasnt "workflow run"; hasnt "label create"
run 0 "head branch agent/* does not dispatch" HEAD_BRANCH=agent/foo; hasnt "workflow run"
run 0 "open fixer PR referencing the issue does not dispatch" \
  FAKE_PRS='[{"number":9,"body":"Fix.\n\nCloses #7\n"}]'; hasnt "workflow run"; hasnt "issue edit"
run 0 "open fixer PR for ANOTHER issue (#70) does not block" FAKE_PRS='[{"number":9,"body":"Closes #70"}]'; has "workflow run"
run 0 "fixer run in progress does not dispatch" FAKE_RUNS='[{"status":"in_progress"}]'; hasnt "workflow run"
run 0 "fixer run queued does not dispatch" FAKE_RUNS='[{"status":"completed"},{"status":"queued"}]'; hasnt "workflow run"
run 0 "attempt-2 label stops (max 2 attempts)" FAKE_ISSUE='{"labels":[{"name":"ci-alert"},{"name":"ci-fixer-attempt-2"}]}'; hasnt "workflow run"; hasnt "issue edit"

# --- happy path
run 0 "happy path: first attempt"; has "label create ci-fixer-attempt-1"; has "issue edit 7 --repo o/r --add-label ci-fixer-attempt-1"
has "workflow run ci-fixer.yml --repo o/r --ref main -f failed_run_id=123 -f failed_sha=abcdef1234567 -f issue_number=7"
# label must be added BEFORE the dispatch
l=$(grep -n "issue edit" "$T/calls" | head -1 | cut -d: -f1); d=$(grep -n "workflow run" "$T/calls" | head -1 | cut -d: -f1)
if [ -n "$l" ] && [ -n "$d" ] && [ "$l" -lt "$d" ]; then echo "ok   -   label before dispatch"; pass=$((pass+1)); else echo "FAIL -   label not before dispatch"; fail=$((fail+1)); fi
run 0 "second attempt increments" FAKE_ISSUE='{"labels":[{"name":"ci-fixer-attempt-1"}]}'; has "--add-label ci-fixer-attempt-2"; has "workflow run"
run 0 "completed runs and unrelated PRs are ignored" FAKE_RUNS='[{"status":"completed"}]' FAKE_PRS='[]'; has "workflow run"
run 0 "custom ref" WORKFLOW_REF=develop; has "--ref develop"

# --- gh failures: visible rc 1, nothing created
run 1 "gh pr list fails -> rc 1, nothing created" FAKE_FAIL=pr; hasnt "label create"; hasnt "issue edit"; hasnt "workflow run"
run 1 "gh run list fails -> rc 1, nothing created" FAKE_FAIL=run; hasnt "issue edit"
run 1 "gh issue view fails -> rc 1, nothing created" FAKE_FAIL=view; hasnt "issue edit"; hasnt "workflow run"
run 1 "unparseable gh output -> rc 1" FAKE_PRS='not json'; hasnt "workflow run"
run 1 "label edit fails -> rc 1, no dispatch" FAKE_FAIL=edit; hasnt "workflow run"
run 1 "dispatch fails -> rc 1" FAKE_FAIL=workflow

# --- invalid input -> rc 2, gh never called
for bad in ISSUE=abc ISSUE= RUN_ID=x1 REPO=nope REPO= "HEAD_SHA=zzz" HEAD_SHA= HEAD_BRANCH= WORKFLOW_NAME= "REPO=a/b;rm" 'ISSUE=7 8'; do
  run 2 "invalid input $bad" "$bad"; hasnt "pr list"
done
run 2 "unsafe WORKFLOW_REF" 'WORKFLOW_REF=-x --foo'

echo "---"; echo "dispatch tests: $pass ok, $fail fail"; [ "$fail" = 0 ]
