#!/usr/bin/env bash
# auto-approve.sh · approve a PR as github-actions[bot] only when class in {R0,R1} AND the aggregator is green, pinned to the exact head;
# otherwise dismiss any earlier approval by this bot (a push that raises the class or turns CI red invalidates it, independent of the
# repository's "dismiss stale reviews" setting). Env: GH_TOKEN REPO PR HEAD_SHA TIER GATE_RESULT
set -uo pipefail
me='github-actions[bot]'
live=$(gh pr view "$PR" -R "$REPO" --json headRefOid,isDraft -q '.headRefOid+" "+(.isDraft|tostring)') || { echo "cannot read PR"; exit 0; }
[ "${live% *}" = "$HEAD_SHA" ] || { echo "head moved ($HEAD_SHA -> ${live% *}): a newer run decides"; exit 0; }
reviews=$(gh api --paginate "repos/$REPO/pulls/$PR/reviews?per_page=100" | jq -s --arg me "$me" '[.[][] | select(.user.login==$me and .state=="APPROVED") | {id, commit_id}]')
dismiss() { gh api -X PUT "repos/$REPO/pulls/$PR/reviews/$1/dismissals" -f message="$2" -f event=DISMISS >/dev/null && echo "dismissed review $1: $2"; }
eligible=false
case "$TIER" in R0 | R1) [ "$GATE_RESULT" = success ] && [ "${live#* }" = false ] && eligible=true ;; esac
if $eligible; then
  have=$(jq -r --arg h "$HEAD_SHA" '[.[] | select(.commit_id==$h)] | length' <<<"$reviews")
  if [ "$have" -gt 0 ]; then echo "already approved at $HEAD_SHA"
  else
    gh api -X POST "repos/$REPO/pulls/$PR/reviews" -f commit_id="$HEAD_SHA" -f event=APPROVE \
      -f body="Automatic approval: class $TIER and the aggregator is green on $HEAD_SHA." >/dev/null && echo "approved $HEAD_SHA (class $TIER)"
  fi
  for id in $(jq -r --arg h "$HEAD_SHA" '.[] | select(.commit_id!=$h) | .id' <<<"$reviews"); do dismiss "$id" "stale: head moved"; done
else
  echo "not eligible (class=$TIER gate=$GATE_RESULT): no approval"
  for id in $(jq -r '.[].id' <<<"$reviews"); do dismiss "$id" "class $TIER / gate $GATE_RESULT: automatic approval no longer applies"; done
fi
