#!/usr/bin/env bash
# ci-expected.sh · what the aggregator expects per risk class. Vendored: identical copy in every repo that carries it. The table (`ci-expected.tsv`) is per repo.
#   ci-expected.sh verdict                    env: TIER TABLE NEEDS_JSON (= toJSON(needs)); writes a table to $GITHUB_STEP_SUMMARY; rc 1 = red
#   ci-expected.sh query <class> <key>        prints true|false (key = a job id or an `@query` row); rc 1 and NO output when the class is not R0..R3, the key is
#                                             not in the table or the table is invalid. It answers the class part only (a job's conditions need the needs JSON: use verdict)
#   ci-expected.sh parity <workflow.yml> <table>   rc 1 when the class list of a job `if:` and the table disagree, or when an `if:` has a form it cannot read
# Table: one row per line, `<job id><TAB><classes>[<TAB><conditions>]` (classes: comma-separated R0..R3; conditions: comma-separated `<needs job>.<output>=<value>`,
# all of which must hold, read from the `outputs` of toJSON(needs)). Blank lines and `#` lines are ignored; a row that starts with `@` is a query for other jobs
# (for example `@shards`), takes no conditions, and is not a job in `needs`. An absent, empty or malformed table, or one without a single job row, is RED, never green.
# Rule: a job expected (its class is listed AND its conditions hold) must end in `success` (an omitted job is RED: GitHub counts `skipped` as success, only this
# table notices); a job not expected may be `skipped`, `success` or absent, never `failure` or `cancelled`. Anything else in `needs` that failed or was cancelled
# is RED too. A job that can be omitted for two reasons (the class and a path filter or a trust flag) gets the second reason as a condition: the aggregator then
# expects it only where both hold. A condition whose input is missing is RED (fail closed). Every entry of `needs` must be an object with a string `result` in
# success|skipped|failure|cancelled (and an object `outputs` when present); anything else, or any internal error (invalid JSON, no jq), is RED, never green.
# Conditions column, strict: no whitespace, no empty token or value, `<job>.<output>=<value>` with [A-Za-z0-9_.-] only, compared EXACTLY with the output (no trim, no case
# folding: GitHub outputs are strings, booleans are `true`/`false` in lower case). A value that reads as a boolean in another spelling (True, YES, on, off, no) is
# "suspicious" and the table is RED. If an input of a condition is missing from `needs` the aggregator is RED even when the class does not require the job (for example class
# R0 and a job that only R3 requires): it fails closed on purpose, the wiring must always pass the producing job in `needs`.
# Parity reads, in each job of the workflow, (1) ONE term `contains(fromJSON('["R2","R3"]'), needs.tier.outputs.tier)` that is a whole term of the top-level `&&` chain of the
# JOB-level `if:` (single-line or multi-line): not negated, not inside a group, no `||` at the top level, nothing but `&&` (or the end of the `if:` / `}}`) before and after it
# (`contains(...) == false` is NOT read as the list); and (2) every top-level `&&` term of the form `needs.<job>.outputs.<x> == '<v>'` (single-quoted literal on the right),
# compared as a set with the conditions column of the table (a typo in either side is RED). Other terms that do not read a needs output or the class (groups,
# negations and `||` included) are free. A term that reads a needs output in another form (`!=`, a group, `||`, the literal on the left, fromJSON(...)) is RED when the job is in the
# table. A job whose `if:` does not mention the class runs for every class (for example the caller of a reusable workflow that must always be published) and the table must
# say R0,R1,R2,R3 for it. Any other way of mentioning the class (negation, several lists, `||`, a group, a comparison, a step-level `if:`) or a job header it cannot read
# (including a quoted key such as `'e':`) is RED ("unsupported if form"), never guessed. Every table job must exist in the workflow.
set -uo pipefail

# normalize_classes <list> -> sorted, de-duplicated, comma-joined; rc 1 on an empty token or a class outside R0..R3
normalize_classes() {
  local s=${1//[[:space:]]/} tok out=""
  [ -n "$s" ] || return 1
  local IFS=,; for tok in $s; do case "$tok" in R0 | R1 | R2 | R3) out="$out$tok"$'\n' ;; *) return 1 ;; esac; done
  printf '%s' "$out" | sort -u | paste -sd, -
}
# normalize_conds <list> -> the list unchanged (order kept) when every token is `<job>.<output>=<value>`; rc 1 (reason on stderr when it is the value) otherwise.
# Strict, nothing is trimmed or case-folded: no whitespace anywhere, no empty token or value, the key is `<job>.<output>` ([A-Za-z0-9_-] each), the value is a
# string of [A-Za-z0-9_.-] (GitHub outputs are strings). A value that reads as a boolean in any other spelling (True, YES, on, off, no...) is "suspicious": the
# boolean outputs of GitHub are exactly `true` or `false`, so the aggregator and the `if:` would silently disagree. Typos like `ture` are not words: parity
# catches them by comparing the value with the literal of the job `if:`.
normalize_conds() {
  local s=$1 tok key val lv
  [ -n "$s" ] || return 1
  case "$s" in *[[:space:]]* | ,* | *, | *,,*) return 1 ;; esac
  local IFS=,; for tok in $s; do
    case "$tok" in '' | *=*=*) return 1 ;; *=*) ;; *) return 1 ;; esac
    key=${tok%%=*}; val=${tok#*=}
    case "$key" in '' | *[!A-Za-z0-9_.-]* | .* | *. | *.*.*) return 1 ;; *.*) ;; *) return 1 ;; esac
    case "$val" in '' | *[!A-Za-z0-9_.-]*) return 1 ;; esac
    lv=$(printf '%s' "$val" | tr '[:upper:]' '[:lower:]')
    case "$lv" in true | false | yes | no | on | off) [ "$val" = true ] || [ "$val" = false ] || { echo "suspicious condition value '$val' for '$key' (boolean outputs are exactly true or false)" >&2; return 1; } ;; esac
  done
  printf '%s' "$s"
}
# table_rows <file> -> `<job><TAB><normalized classes><TAB><conditions or ->` per row; rc 1 + a message on stderr when absent, empty or malformed
table_rows() {
  local f=$1 line job cls cnd rest n seen="" out="" norm
  [ -n "$f" ] && [ -r "$f" ] && [ ! -d "$f" ] || { echo "expected-jobs table '$f' is missing or unreadable" >&2; return 1; }
  n=0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in '' | '#'* | [[:space:]]*'#'*) continue ;; esac
    case "$line" in *$'\t'*) ;; *) echo "expected-jobs table: row without a TAB: '$line'" >&2; return 1 ;; esac
    job=${line%%$'\t'*}; rest=${line#*$'\t'}; cls=$rest; cnd=-
    case "$rest" in *$'\t'*)
      cls=${rest%%$'\t'*}; cnd=${rest#*$'\t'}
      case "$cnd" in *$'\t'*) echo "expected-jobs table: more than three columns: '$line'" >&2; return 1 ;; esac
      cnd=$(normalize_conds "$cnd") || { echo "expected-jobs table: invalid conditions for '$job' (want <job>.<output>=<value>,... without spaces; boolean values exactly true|false)" >&2; return 1; }
      case "$job" in @*) echo "expected-jobs table: a query row ('$job') takes no conditions" >&2; return 1 ;; esac ;;
    esac
    [ -n "$job" ] || { echo "expected-jobs table: empty job id: '$line'" >&2; return 1; }
    norm=$(normalize_classes "$cls") || { echo "expected-jobs table: invalid classes '$cls' for '$job'" >&2; return 1; }
    case $'\n'"$seen" in *$'\n'"$job"$'\n'*) echo "expected-jobs table: duplicated job '$job'" >&2; return 1 ;; esac
    seen="$seen$job"$'\n'; out="$out$job"$'\t'"$norm"$'\t'"$cnd"$'\n'; n=$((n + 1))
  done <"$f"
  [ "$n" -gt 0 ] || { echo "expected-jobs table has no rows" >&2; return 1; }
  printf '%s' "$out"
}
in_list() { case ",$2," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }
# row_verdict <class> <classes> <result> -> `<yes|no> <ok|RED>` (result: success skipped failure cancelled absent)
row_verdict() {
  if in_list "$1" "$2"; then
    [ "$3" = success ] && echo "yes ok" || echo "yes RED"
  else
    case "$3" in success | skipped | absent) echo "no ok" ;; *) echo "no RED" ;; esac
  fi
}
# The workflow scanner (awk). Emits: `H<TAB>job` per recognized job header, `L<TAB>job<TAB>classes` for a job whose job-level `if:` carries the supported class list,
# `E<TAB>message` for anything it cannot read. Job headers are the 2-space-indented keys under `jobs:`; the job-level `if:` is the key at 4 spaces.
read -r -d '' SCAN_AWK <<'AWK'
function indent(s,  t) { t = s; sub(/[^ ].*$/, "", t); return length(t) }
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
function count(s, pat,  n) { n = 0; while (match(s, pat)) { n++; s = substr(s, RSTART + RLENGTH) } return n }
function finish_if(  t, re, p, i, c, depth, inq, k, cls, top_or, prev, hastier, before, after, n, cur, parts, j, pp, lhs, val) {
  if (job == "" || !hasif) { hasif = 0; return }
  hasif = 0; t = ift; gsub(/\$\{\{/, " ", t); gsub(/\}\}/, " ", t)
  hastier = index(t, "needs.tier.outputs.tier") > 0; cls = ""
  if (hastier) {
    if (count(t, "needs\\.tier\\.outputs\\.tier") > 1) { print "E\tunsupported if form: job '" job "' mentions the class more than once in its if:"; return }
    re = "contains\\(fromJSON\\(" q "\\[[^]]*\\]" q "\\),[ ]*needs\\.tier\\.outputs\\.tier\\)"
    if (!match(t, re)) { print "E\tunsupported if form: job '" job "' mentions the class other than as contains(fromJSON('[...]'), needs.tier.outputs.tier)"; return }
    p = RSTART; k = substr(t, RSTART, RLENGTH)
    depth = 0; inq = 0; top_or = 0; prev = ""
    for (i = 1; i <= length(t); i++) {
      c = substr(t, i, 1)
      if (i == p) {
        if (depth != 0) { print "E\tunsupported if form: job '" job "' has the class list inside a group"; return }
        if (prev == "!") { print "E\tunsupported if form: job '" job "' negates the class list"; return }
        i += length(k) - 1; prev = ")"; continue
      }
      if (c == q) { inq = !inq; continue }
      if (inq) continue
      if (c == "(") depth++
      else if (c == ")") depth--
      else if (c == "|" && substr(t, i + 1, 1) == "|" && depth == 0) top_or = 1
      if (c != " " && c != "\t") prev = c
    }
    if (top_or) { print "E\tunsupported if form: job '" job "' combines the class list with || at the top level"; return }
    # the list is a whole term of the && chain: only && (or nothing) may touch it on either side (no comparison, no arithmetic, no stray text)
    before = trim(substr(t, 1, p - 1)); after = trim(substr(t, p + length(k)))
    if (before != "" && substr(before, length(before) - 1) != "&&") { print "E\tunsupported if form: job '" job "' has something other than && before the class list"; return }
    if (after != "" && substr(after, 1, 2) != "&&") { print "E\tunsupported if form: job '" job "' has something other than && after the class list (a comparison such as == false is not read)"; return }
    cls = k; sub(/^[^[]*\[/, "", cls); sub(/\].*$/, "", cls); gsub(/[" ]/, "", cls)
  }
  # conditions: every top-level && term that reads a needs output (other than the class) must be exactly needs.<job>.outputs.<x> == '<v>'
  n = 0; cur = ""; depth = 0; inq = 0
  for (i = 1; i <= length(t); i++) {
    c = substr(t, i, 1)
    if (c == q) inq = !inq
    else if (!inq) {
      if (c == "(") depth++
      else if (c == ")") depth--
      else if (c == "&" && substr(t, i + 1, 1) == "&" && depth == 0) { parts[++n] = cur; cur = ""; i++; continue }
    }
    cur = cur c
  }
  parts[++n] = cur
  for (j = 1; j <= n; j++) {
    pp = trim(parts[j])
    if (pp == "" || index(pp, "needs.tier.outputs.tier") > 0) continue
    if (pp !~ /needs\.[A-Za-z0-9_-]+\.outputs\./) continue
    if (match(pp, "^needs\\.[A-Za-z0-9_-]+\\.outputs\\.[A-Za-z0-9_-]+[ ]*==[ ]*" q "[^" q "]*" q "$")) {
      lhs = pp; sub(/[ ]*==.*$/, "", lhs); sub(/^needs\./, "", lhs); sub(/\.outputs\./, ".", lhs)
      val = pp; sub("^[^" q "]*" q, "", val); sub(q "$", "", val)
      print "C\t" job "\t" lhs "=" val
    } else print "U\t" job "\tunsupported if form: job '" job "' reads a needs output in a form parity cannot compare with the table (want a top-level && term needs.<job>.outputs.<x> == '<v>'): " pp
  }
  if (hastier) print "L\t" job "\t" cls
}
function endjob() { finish_if(); job = ""; cif = 0; sif = 0 }
BEGIN { q = sprintf("%c", 39); injobs = 0; njobs = 0; cif = 0; sif = 0; hasif = 0 }
{ line = $0; sub(/\r$/, "", line) }
!injobs { if (line ~ /^jobs:[ \t]*(#.*)?$/) injobs = 1; next }
line ~ /^[ \t]*$/ { next }
line ~ /^[ \t]*#/ { next }
{
  ind = indent(line)
  if (ind == 0) { endjob(); injobs = 0; next }
  if (cif && ind > 4) { v = trim(line); sub(/[ \t]+#.*$/, "", v); ift = ift " " v; next }
  if (cif) { cif = 0; finish_if() }
  if (sif && ind > sifind) { if (line ~ /needs\.tier\.outputs\.tier/) print "E\tunsupported if form: a step-level if: of job '" job "' mentions the class (not attributable to the job)"; next }
  sif = 0
  if (ind == 2) {
    endjob()
    if (line ~ /^  [A-Za-z0-9_-]+:[ \t]*(#.*)?$/) { job = line; sub(/^  /, "", job); sub(/:.*$/, "", job); njobs++; print "H\t" job }
    else print "E\tunsupported if form: unrecognized job header: " trim(line)
    next
  }
  if (job == "") next
  if (ind == 4 && line ~ /^    if:/) { v = line; sub(/^    if:[ \t]*/, "", v); if (v !~ /^[>|][-+0-9]*[ \t]*$/) { sub(/[ \t]+#.*$/, "", v); ift = v } else ift = ""; hasif = 1; cif = 1; next }
  if (ind > 4 && line ~ /^[ ]*(- +)?if:/) {
    sifind = ind; if (line ~ /^[ ]*- +if:/) sifind = ind + 2
    sif = 1
    if (line ~ /needs\.tier\.outputs\.tier/) print "E\tunsupported if form: a step-level if: of job '" job "' mentions the class (not attributable to the job)"
    next
  }
}
END { endjob(); if (njobs == 0) print "E\tno job found under jobs: (job ids must be keys indented by 2 spaces)" }
AWK
# workflow_scan <workflow.yml> -> the scanner output
workflow_scan() { awk "$SCAN_AWK" "$1"; }
# lookup_result <results-tsv> <job> -> the result of a job in `needs`, or `absent` when the job is not in it
lookup_result() { printf '%s\n' "$1" | awk -F'\t' -v j="$2" '$1 == j { print $2; f = 1; exit } END { if (!f) print "absent" }'; }
# conditions_hold <outputs-tsv> <conditions> -> rc 0 all hold, 1 one does not, 2 an input is missing (message on stderr)
conditions_hold() {
  local tok key val got rc=0 IFS=,
  for tok in $2; do
    key=${tok%%=*}; val=${tok#*=}
    got=$(printf '%s\n' "$1" | awk -F'\t' -v k="${key%%.*}" -v o="${key#*.}" '$1 == k && $2 == o { print $3; f = 1; exit } END { if (!f) exit 3 }') || { echo "condition input '$key' is missing from needs" >&2; return 2; }
    [ "$got" = "$val" ] || rc=1
  done
  return "$rc"
}
cmd_verdict() {
  local tier=${TIER:-} needs=${NEEDS_JSON:-} sum=${GITHUB_STEP_SUMMARY:-/dev/null} red=0 rows job cls cnd res v vv exp bad results outs eff crc err jobrows=0 key
  case "$tier" in R0 | R1 | R2 | R3) ;; *) echo "::error::class '$tier' is not R0..R3"; return 1 ;; esac
  command -v jq >/dev/null 2>&1 || { echo "::error::jq is not available: aggregator RED"; return 1; }
  jq -e 'type == "object"' >/dev/null 2>&1 <<<"$needs" || { echo "::error::NEEDS_JSON is not a JSON object"; return 1; }
  # every entry must be {result: success|skipped|failure|cancelled[, outputs: object]}: anything else (or a jq error) is RED, never skipped over
  bad=$(jq -r 'to_entries[] | select(if (.value | type) != "object" then true elif (.value.result | type) != "string" then true elif ((.value.result) | IN("success","skipped","failure","cancelled") | not) then true elif ((.value.outputs // {}) | type) != "object" then true else false end) | .key' <<<"$needs") \
    || { echo "::error::NEEDS_JSON could not be read: aggregator RED"; return 1; }
  [ -z "$bad" ] || { echo "::error::needs entries without a valid result (success|skipped|failure|cancelled): $(echo $bad | sed "s/[^ ][^ ]*/'&'/g")"; return 1; }
  results=$(jq -r 'to_entries[] | [.key, .value.result] | @tsv' <<<"$needs") || { echo "::error::NEEDS_JSON could not be read: aggregator RED"; return 1; }
  outs=$(jq -r 'to_entries[] | .key as $k | (.value.outputs // {}) | to_entries[] | [$k, .key, (.value | tostring)] | @tsv' <<<"$needs") || { echo "::error::NEEDS_JSON outputs could not be read: aggregator RED"; return 1; }
  rows=$(table_rows "${TABLE:-}") || { echo "::error::expected-jobs table invalid: aggregator RED"; return 1; }
  while IFS=$'\t' read -r job cls cnd; do case "$job" in '' | @*) ;; *) jobrows=$((jobrows + 1)) ;; esac; done <<<"$rows"
  [ "$jobrows" -gt 0 ] || { echo "::error::expected-jobs table has no job row (only @query rows): it expects nothing, aggregator RED"; return 1; }
  { echo "### Aggregator: expected jobs for $tier"; echo; echo '| job | expected | result | verdict |'; echo '|---|---|---|---|'; } >>"$sum"
  while IFS=$'\t' read -r job cls cnd; do
    [ -n "$job" ] || continue
    case "$job" in @*) continue ;; esac
    res=$(lookup_result "$results" "$job")
    eff=$cls
    if [ "$cnd" != - ]; then
      # no temp file: the error text is captured in a variable, and any rc other than 0 (holds) or 1 (does not) is RED
      err=$(conditions_hold "$outs" "$cnd" 2>&1); crc=$?
      case "$crc" in
        0) ;;
        1) eff=- ;;
        2) echo "::error::job '$job': $err"; red=1; eff=- ;;
        *) echo "::error::job '$job': its conditions could not be evaluated (rc $crc)"; red=1; eff=- ;;
      esac
    fi
    vv=$(row_verdict "$tier" "$eff" "$res"); read -r exp v <<<"$vv"
    case "$exp:$v" in yes:ok | yes:RED | no:ok | no:RED) ;; *) echo "::error::job '$job': no verdict could be computed"; exp=${exp:-?}; v=RED ;; esac
    echo "| $job | $exp | $res | $v |" >>"$sum"
    [ "$v" = RED ] && { echo "::error::job '$job' (expected=$exp) ended '$res' for class $tier"; red=1; }
  done <<<"$rows"
  while IFS=$'\t' read -r key res; do
    [ -n "$key" ] || continue
    printf '%s\n' "$rows" | awk -F'\t' -v j="$key" '$1 == j { f = 1 } END { exit !f }' && continue
    case "$res" in failure | cancelled) echo "::error::failed or cancelled: $key"; red=1 ;; esac
  done <<<"$results"
  if [ "$red" = 0 ]; then echo "aggregator: all expected jobs for $tier succeeded"; else echo "aggregator: RED for $tier"; fi
  return "$red"
}
cmd_query() {
  local rows cls
  case "${1:-}" in R0 | R1 | R2 | R3) ;; *) echo "query: class '${1:-}' is not R0..R3" >&2; return 1 ;; esac
  rows=$(table_rows "${TABLE:-}") || return 1
  cls=$(printf '%s' "$rows" | awk -F'\t' -v k="${2:-}" '$1 == k { print $2 }')
  [ -n "$cls" ] || { echo "query: key '${2:-}' is not in the table" >&2; return 1; }
  if in_list "$1" "$cls"; then echo true; else echo false; fi
}
cmd_parity() {
  local yml=${1:-} table=${2:-} rows scan rc=0 kind job cls got msg want have
  [ -r "$yml" ] && [ ! -d "$yml" ] || { echo "parity: workflow '$yml' is missing" >&2; return 1; }
  rows=$(table_rows "$table") || return 1
  scan=$(workflow_scan "$yml") || { echo "parity: the workflow could not be read" >&2; return 1; }
  while IFS=$'\t' read -r kind job cls; do [ "$kind" = E ] && { echo "parity: $job" >&2; rc=1; }; done <<<"$scan"
  while IFS=$'\t' read -r job cls got; do
    [ -n "$job" ] || continue
    case "$job" in @*) continue ;; esac
    printf '%s\n' "$scan" | awk -F'\t' -v j="$job" '$1 == "H" && $2 == j { f = 1 } END { exit !f }' || { echo "parity: table job '$job' is not a job of the workflow" >&2; rc=1; continue; }
    printf '%s\n' "$scan" | awk -F'\t' -v j="$job" '$1 == "U" && $2 == j { print "parity: " $3 }' | grep . >&2 && rc=1
    want=$(printf '%s\n' "$got" | tr ',' '\n' | grep -v -e '^-$' -e '^$' | sort -u | paste -sd, -)
    have=$(printf '%s\n' "$scan" | awk -F'\t' -v j="$job" '$1 == "C" && $2 == j { print $3 }' | sort -u | paste -sd, -)
    [ "$have" = "$want" ] || { echo "parity: job '$job' if: has the conditions '${have:--}', the table has '${want:--}'" >&2; rc=1; }
    msg=$(printf '%s\n' "$scan" | awk -F'\t' -v j="$job" '$1 == "L" && $2 == j { print $3 }')
    if [ -z "$msg" ]; then
      [ "$cls" = R0,R1,R2,R3 ] || { echo "parity: job '$job' has no class list in its if:, table says '$cls'" >&2; rc=1; }
    else
      msg=$(normalize_classes "$msg") || msg="invalid:$msg"
      [ "$msg" = "$cls" ] || { echo "parity: job '$job' if: has '$msg', table has '$cls'" >&2; rc=1; }
    fi
  done <<<"$rows"
  while IFS=$'\t' read -r kind job cls; do
    [ "$kind" = L ] || continue
    printf '%s\n' "$rows" | awk -F'\t' -v j="$job" '$1 == j { f = 1 } END { exit !f }' || { echo "parity: job '$job' has a class list in its if: but is not in the table" >&2; rc=1; }
  done <<<"$scan"
  return "$rc"
}
main() {
  case "${1:-}" in
    verdict) cmd_verdict ;;
    query) shift; cmd_query "$@" ;;
    parity) shift; cmd_parity "$@" ;;
    *) echo "usage: ci-expected.sh verdict | query <class> <key> | parity <workflow.yml> <table>" >&2; return 2 ;;
  esac
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; exit $?; fi
