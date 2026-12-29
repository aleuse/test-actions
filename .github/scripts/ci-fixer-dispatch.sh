#!/usr/bin/env bash
# Decide whether to dispatch the ci-fixer workflow for a red scheduled run, and dispatch it.
# Inputs (environment; the calling workflow fills them from github.event.workflow_run):
#   GH_TOKEN (actions: write, issues: write, pull-requests: read)  REPO (owner/repo)  ISSUE (alert issue number)
#   WORKFLOW_NAME  RUN_ID  HEAD_SHA  HEAD_BRANCH   optional: WORKFLOW_REF (ref that holds ci-fixer.yml, default main)
# Does NOT dispatch when:
#   - the failed run's head branch starts with claude/ or agent/ (breaks fixer-on-fixer loops);
#   - an open PR labelled ci-fixer already references the issue ("Closes #<issue>");
#   - a ci-fixer run is queued or in progress;
#   - the issue already carries ci-fixer-attempt-2 (max 2 attempts).
# When it dispatches, the attempt label (ci-fixer-attempt-N, created if missing) is set BEFORE the dispatch.
# rc: 0 ok / nothing to do . 1 gh failure (job goes red, nothing is created if the state could not be read) . 2 invalid input.
# Test: ci-fixer-dispatch.test.sh (fake gh through GH_BIN).
set -uo pipefail
GH=${GH_BIN:-gh}
REPO=${REPO:-}; ISSUE=${ISSUE:-}; RUN_ID=${RUN_ID:-}; HEAD_SHA=${HEAD_SHA:-}; HEAD_BRANCH=${HEAD_BRANCH:-}
WORKFLOW_NAME=${WORKFLOW_NAME:-}; REF=${WORKFLOW_REF:-main}
FIXER=ci-fixer.yml; PR_LABEL=ci-fixer; ATTEMPT_PREFIX=ci-fixer-attempt-

bad() { echo "ci-fixer-dispatch: $1" >&2; exit 2; }
case "$REPO" in */*/*|*[!A-Za-z0-9._/-]*|/*|*/|'') bad "invalid REPO" ;; */*) ;; *) bad "invalid REPO" ;; esac
case "$ISSUE" in ''|*[!0-9]*) bad "invalid ISSUE" ;; esac
case "$RUN_ID" in ''|*[!0-9]*) bad "invalid RUN_ID" ;; esac
case "$HEAD_SHA" in ''|*[!0-9a-fA-F]*) bad "invalid HEAD_SHA" ;; esac
if [ "${#HEAD_SHA}" -lt 7 ] || [ "${#HEAD_SHA}" -gt 64 ]; then bad "invalid HEAD_SHA"; fi
[ -n "$HEAD_BRANCH" ] || bad "missing HEAD_BRANCH"
[ -n "$WORKFLOW_NAME" ] || bad "missing WORKFLOW_NAME"
case "$REF" in ''|-*|*[!A-Za-z0-9._/-]*) bad "invalid WORKFLOW_REF" ;; esac

case "$HEAD_BRANCH" in
  claude/*|agent/*) echo "ci-fixer-dispatch: head branch '$HEAD_BRANCH' is a fixer/agent branch: not dispatching (loop guard)"; exit 0 ;;
esac

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
err() { echo "ci-fixer-dispatch: $1: $(head -c 300 "$TMP/err")" >&2; exit 1; }

# 1) an open fixer PR that references this issue
"$GH" pr list --repo "$REPO" --state open --label "$PR_LABEL" --limit 100 --json number,body > "$TMP/prs.json" 2>"$TMP/err" || err "cannot list PRs"
N=$(jq -r --arg re "Closes #$ISSUE([^0-9]|\$)" '[.[] | select((.body // "") | test($re))] | length' "$TMP/prs.json" 2>/dev/null) \
  || { echo "ci-fixer-dispatch: unreadable PR list" >&2; exit 1; }
if [ "$N" != 0 ]; then echo "ci-fixer-dispatch: an open fixer PR already references #$ISSUE: nothing to do"; exit 0; fi

# 2) a fixer run already queued/in progress
"$GH" run list --repo "$REPO" --workflow "$FIXER" --limit 50 --json status > "$TMP/runs.json" 2>"$TMP/err" || err "cannot list runs"
N=$(jq -r '[.[] | select(.status=="queued" or .status=="in_progress" or .status=="waiting" or .status=="pending" or .status=="requested")] | length' "$TMP/runs.json" 2>/dev/null) \
  || { echo "ci-fixer-dispatch: unreadable run list" >&2; exit 1; }
if [ "$N" != 0 ]; then echo "ci-fixer-dispatch: a fixer run is already in progress: nothing to do"; exit 0; fi

# 3) attempts used so far
"$GH" issue view "$ISSUE" --repo "$REPO" --json labels > "$TMP/issue.json" 2>"$TMP/err" || err "cannot read issue #$ISSUE"
LABELS=$(jq -r '.labels[].name' "$TMP/issue.json" 2>/dev/null) || { echo "ci-fixer-dispatch: unreadable issue" >&2; exit 1; }
if grep -qx "${ATTEMPT_PREFIX}2" <<<"$LABELS"; then
  echo "ci-fixer-dispatch: #$ISSUE already has ${ATTEMPT_PREFIX}2 (max 2 attempts): leaving it to a human"; exit 0
fi
if grep -qx "${ATTEMPT_PREFIX}1" <<<"$LABELS"; then ATTEMPT=2; else ATTEMPT=1; fi

# 4) label first (create if missing; an existing label makes create fail, which is fine), then dispatch
"$GH" label create "${ATTEMPT_PREFIX}$ATTEMPT" --repo "$REPO" --color FBCA04 --description "ci-fixer attempt $ATTEMPT of 2" >/dev/null 2>&1 || true
"$GH" issue edit "$ISSUE" --repo "$REPO" --add-label "${ATTEMPT_PREFIX}$ATTEMPT" >/dev/null 2>"$TMP/err" || err "cannot label #$ISSUE"
if ! "$GH" workflow run "$FIXER" --repo "$REPO" --ref "$REF" -f "failed_run_id=$RUN_ID" -f "failed_sha=$HEAD_SHA" -f "issue_number=$ISSUE" >/dev/null 2>"$TMP/err"; then
  # do not burn an attempt that never started
  "$GH" issue edit "$ISSUE" --repo "$REPO" --remove-label "${ATTEMPT_PREFIX}$ATTEMPT" >/dev/null 2>&1 || true
  err "cannot dispatch $FIXER"
fi
echo "ci-fixer-dispatch: dispatched $FIXER for #$ISSUE (attempt $ATTEMPT, run $RUN_ID, workflow '$WORKFLOW_NAME')"
