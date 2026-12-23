#!/usr/bin/env bash
# ci-expected.sh · what the aggregator expects per class.
#   ci-expected.sh verdict   env: TIER TABLE NEEDS_JSON(toJSON(needs)) -> table on stdout/$GITHUB_STEP_SUMMARY; rc 1 = red
#   ci-expected.sh query <tier> <key>   -> true|false (key = job id or @query)
#   ci-expected.sh parity <ci.yml> <table>   -> rc 1 if the fromJSON class list of a job `if:` differs from the table
# Rule: expected for the class -> result must be `success` (a skipped expected job is RED); not expected -> skipped|success, never failure/cancelled.
set -uo pipefail
rows() { grep -vE '^[[:space:]]*(#|$)' "$1"; }
valid() { case "$1" in R0 | R1 | R2 | R3) return 0 ;; *) return 1 ;; esac; }
in_list() { case ",$2," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }
case "${1:-}" in
  query)
    valid "${2:-}" || { echo false; exit 0; }
    cls=$(rows "${TABLE:?}" | awk -F'\t' -v k="$3" '$1==k {print $2}')
    in_list "$2" "$cls" && echo true || echo false ;;
  verdict)
    needs=${NEEDS_JSON:-}; [ -n "$needs" ] || needs="{}"
    tier=${TIER:-}; sum=${GITHUB_STEP_SUMMARY:-/dev/null}; red=0
    valid "$tier" || { echo "::error::class '$tier' is not R0..R3"; exit 1; }
    { echo "### Aggregator: expected jobs for $tier"; echo; echo '| job | expected | result | verdict |'; echo '|---|---|---|---|'; } >>"$sum"
    while IFS=$'\t' read -r job cls; do
      case "$job" in @*) continue ;; esac
      res=$(jq -r --arg j "$job" '.[$j].result // "absent"' <<<"$needs")
      if in_list "$tier" "$cls"; then exp=yes; [ "$res" = success ] && v=ok || { v=RED; red=1; }
      else exp=no; case "$res" in success | skipped | absent) v=ok ;; *) v=RED; red=1 ;; esac; fi
      echo "| $job | $exp | $res | $v |" >>"$sum"
      [ "$v" = RED ] && echo "::error::job '$job' (expected=$exp) ended '$res' for class $tier"
    done < <(rows "${TABLE:?}")
    # anything else in needs that failed or was cancelled is red too (tier, plan, ...)
    bad=$(jq -r 'to_entries[] | select(.value.result=="failure" or .value.result=="cancelled") | .key' <<<"$needs")
    [ -z "$bad" ] || { echo "::error::failed/cancelled: $bad"; red=1; }
    [ "$red" = 0 ] && echo "aggregator: all expected jobs for $tier succeeded" || echo "aggregator: RED for $tier"
    exit "$red" ;;
  parity)
    yml=$2; table=$3; rc=0
    while IFS=$'\t' read -r job cls; do
      case "$job" in @*) continue ;; esac
      got=$(awk -v j="  $job:" '$0==j {on=1; next} on && /^  [A-Za-z0-9_-]+:/ {on=0} on && /fromJSON\(/ {print; exit}' "$yml" |
        sed -n "s/.*fromJSON('\[\([^]]*\)\]').*/\1/p" | tr -d '" ')
      [ -n "$got" ] || continue # no class list in the if: (the always-running caller of the reusable workflow)
      [ "$got" = "$cls" ] || { echo "parity: job '$job' if: has '${got:-none}', table has '$cls'" >&2; rc=1; }
    done < <(rows "$table")
    exit "$rc" ;;
  *) echo "usage: $0 verdict | query <tier> <key> | parity <ci.yml> <table>" >&2; exit 2 ;;
esac
