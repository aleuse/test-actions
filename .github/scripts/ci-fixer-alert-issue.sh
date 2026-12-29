#!/usr/bin/env bash
# Sandbox stand-in for the product "CI alert" step: find or open ONE issue per red scheduled workflow and print `issue=<number>`
# as the last line (the workflow appends it to $GITHUB_OUTPUT). Idempotent per run id.
# Inputs (environment): GH_TOKEN (issues: write)  REPO  WORKFLOW_NAME  RUN_ID   optional: RUN_URL
# rc: 0 ok . 1 gh failure (nothing is created if issues could not be listed) . 2 invalid input. Test: ci-fixer-alert-issue.test.sh
set -uo pipefail
GH=${GH_BIN:-gh}
REPO=${REPO:-}; RUN_ID=${RUN_ID:-}; RUN_URL=${RUN_URL:-}
# the name is edited by whoever edits the workflow: single line, no control characters, backticks or $ (it goes into a title and a markdown body)
WORKFLOW_NAME=$(printf '%s' "${WORKFLOW_NAME:-}" | tr '\r\n\t' '   ' | tr -d '`$\000-\037' | sed -e 's/  */ /g' -e 's/^ //' -e 's/ $//' | cut -c1-120)
bad() { echo "ci-fixer-alert-issue: $1" >&2; exit 2; }
case "$REPO" in */*/*|*[!A-Za-z0-9._/-]*|/*|*/|'') bad "invalid REPO" ;; */*) ;; *) bad "invalid REPO" ;; esac
[ -n "$WORKFLOW_NAME" ] || bad "missing WORKFLOW_NAME"
case "$RUN_ID" in ''|*[!0-9]*) bad "invalid RUN_ID" ;; esac
case "$RUN_URL" in http*|"") ;; *) RUN_URL="" ;; esac
[ -n "$RUN_URL" ] || RUN_URL="https://github.com/$REPO/actions/runs/$RUN_ID"

LABEL=ci-alert
TITLE="[$LABEL] $WORKFLOW_NAME is red"
MARK="run/$RUN_ID"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
err() { echo "ci-fixer-alert-issue: $1: $(head -c 300 "$TMP/err")" >&2; exit 1; }

"$GH" issue list --repo "$REPO" --label "$LABEL" --state open --limit 200 --json number,title > "$TMP/list.json" 2>"$TMP/err" || err "cannot list issues"
NUM=$(jq -r --arg t "$TITLE" '[.[] | select(.title==$t)] | sort_by(.number) | .[0].number // empty' "$TMP/list.json" 2>/dev/null) \
  || { echo "ci-fixer-alert-issue: unreadable issue list" >&2; exit 1; }

if [ -n "$NUM" ]; then
  "$GH" issue view "$NUM" --repo "$REPO" --json body,comments > "$TMP/view.json" 2>"$TMP/err" || err "cannot read #$NUM"
  if ! jq -e --arg m "$MARK" '([.body] + [.comments[]?.body]) | map(select(. != null and contains($m))) | length > 0' "$TMP/view.json" >/dev/null 2>&1; then
    printf 'Still red.\n\n- Run: [%s](%s)\n' "$MARK" "$RUN_URL" > "$TMP/body.md"
    "$GH" issue comment "$NUM" --repo "$REPO" --body-file "$TMP/body.md" >/dev/null 2>"$TMP/err" || err "cannot comment on #$NUM"
  fi
  echo "issue=$NUM"; exit 0
fi

"$GH" label create "$LABEL" --repo "$REPO" --color B60205 --description "Scheduled workflow red (automatic alert)" >/dev/null 2>&1 || true
printf 'A scheduled workflow finished red.\n\n- Workflow: %s\n- Run: [%s](%s)\n' "$WORKFLOW_NAME" "$MARK" "$RUN_URL" > "$TMP/body.md"
URL=$("$GH" issue create --repo "$REPO" --title "$TITLE" --label "$LABEL" --body-file "$TMP/body.md" 2>"$TMP/err") || err "cannot create the issue"
NUM=${URL##*/}
case "$NUM" in ''|*[!0-9]*) echo "ci-fixer-alert-issue: cannot parse the issue number from '$URL'" >&2; exit 1 ;; esac
echo "issue=$NUM"
