#!/usr/bin/env bash
# ci-tier-run.sh · wraps ci-tier.sh for the `tier` job. Runs with cwd = merge checkout (diff HEAD^1..HEAD); scripts and table come
# from the BASE checkout (BASE_DIR). Prints tier=/reason= to $GITHUB_OUTPUT and a summary to $GITHUB_STEP_SUMMARY. Never exits non-zero.
# Inputs (env): BASE_DIR EVENT_NAME CI_TIERS LABELS(json, payload) LIVE_LABELS(json, optional) CLASSIFIER(optional override, tests only)
# Policy: not a PR -> R3 (everything runs, as a push to the default branch does today); CI_TIERS != on -> R3 (the brake returns the full
# pre-tiers CI, e2e included); classifier failure/garbage -> R2; labels ci:full (>=R2) and ci:critical (R3) only raise.
set -uo pipefail
out=${GITHUB_OUTPUT:-/dev/stdout}; sum=${GITHUB_STEP_SUMMARY:-/dev/null}
emit() { # tier reason [detail-file]
  printf 'tier=%s\nreason=%s\n' "$1" "$2" >>"$out"
  { echo "### CI class: **$1**"; echo; echo "reason: $2"; echo
    if [ -n "${3:-}" ] && [ -s "$3" ]; then echo '```'; cat "$3"; echo '```'; fi; } >>"$sum"
  echo "tier=$1 ($2)"
  exit 0
}
base=${BASE_DIR:?}
[ "${EVENT_NAME:-}" = pull_request ] || emit R3 "event ${EVENT_NAME:-?} is not a pull request: full CI"
[ "${CI_TIERS:-}" = on ] || emit R3 "CI_TIERS='${CI_TIERS:-}' (not on): full CI (brake)"
labels=$(jq -c -s 'add // [] | unique' <(printf '%s' "${LABELS:-[]}" | jq -c . 2>/dev/null || echo '[]') \
  <(printf '%s' "${LIVE_LABELS:-[]}" | jq -c . 2>/dev/null || echo '[]') 2>/dev/null) || labels='[]'
has() { jq -e --arg l "$1" 'index($l) != null' <<<"$labels" >/dev/null 2>&1; }
min=R0; why=""
if has ci:critical; then min=R3; why=" (label ci:critical)"; elif has ci:full; then min=R2; why=" (label ci:full)"; fi
classifier=${CLASSIFIER:-$base/.github/scripts/ci-tier.sh}
errf=$(mktemp); trap 'rm -f "$errf"' EXIT
res=$(bash "$classifier" --table "$base/.github/ci-tiers" --git HEAD^1 HEAD --min "$min" --explain 2>"$errf"); rc=$?
tier=$(printf '%s\n' "$res" | sed -n 's/^tier=\(R[0-3]\)$/\1/p' | tail -n1)
if [ "$rc" -ne 0 ] || [ -z "$tier" ]; then
  echo "classifier failed (rc=$rc, output='$res')" >>"$errf"
  # fail safe: R2 (today's gated CI), still honouring labels
  t=2; case "$min" in R3) t=3 ;; esac
  emit "R$t" "classifier error -> R2$why" "$errf"
fi
emit "$tier" "path classification$why" "$errf"
