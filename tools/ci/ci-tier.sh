#!/usr/bin/env bash
# ci-tier.sh · classify a change set into a risk class (R0..R3) from path patterns. Vendored: identical copy in every repo that carries it (hash-gated).
#
# Usage:
#   ci-tier.sh --table <file> (--names <file> | --git <rev-a> <rev-b>) [--min R<n>] [--explain] [--strict]
#   ci-tier.sh --table <file> --lint-table [--strict]
#     --names   one entry per line, as `git diff --raw -M` (`:<omode> <nmode> <osha> <nsha> <status>TAB<path>[TAB<path2>]`)
#               or `git diff --name-status -M` (`<status>TAB<path>[TAB<path2>]`; carries no modes, so rule (c) below cannot apply)
#               CRLF line endings are accepted and classify like LF.
#     --git     runs `git diff --raw -M <rev-a> <rev-b>` (in a merge-commit checkout: `--git HEAD^1 HEAD`, needs fetch-depth 2).
#               A revision that starts with `-` is an argument error (rc 2), never an option of git.
#     --min     raise the lowest class the result may have (labels set from the workflow only raise)
#     --explain write one line per classified path to stderr: `R<n> TAB <path> TAB <line>:<rule> | no-match`, then `driver TAB R<n> TAB <path> TAB <rule>`
#     --strict  test use: failures exit non-zero (2) instead of falling back to R2 with exit 0
#     --lint-table  checks the table alone: a warning on stderr for each rule that can never match because an earlier directory
#               rule of another class already matches all its paths (see the lint notes below). Prints no tier. Exit 0; 1 with --strict.
# Output (stdout, safe for `>> "$GITHUB_OUTPUT"`): `tier=R<n>`.
#
# Table (`ci-tiers`, one per repo): lines `R<0-3> <glob>`; blank lines and lines starting with `#` are ignored.
#   Evaluated top to bottom; per path the FIRST matching rule wins; no match -> R2. R0 and R1 are therefore opt-in allow-lists.
#   Globs are anchored at the repo root, case-sensitive: `*` any run of characters except `/`; `**` any run including `/`
#   (`dir/**` = everything below dir; `**/x` = x at any depth; `a/**/b` = a/b and deeper); `?` one character except `/`;
#   a pattern ending in `/` is a directory prefix (`dir/` = `dir/**`). Invalid lines (skipped, result floored at R2):
#   not exactly `R<0-3> <glob>`; a glob with a leading `/`, with `[ ] { } \ !` (unsupported, so they never silently fail to match)
#   or with three or more `*` in a row; a glob ending in `**/` (`R0 **/` and `dir/**/` are typos: write `**/x`, `dir/` or `dir/**`);
#   and, for R0/R1 only, a catch-all glob made of `*`, `/` and a `**` (`**`, `**/*`, `**/**`): an allow-list must not match every path.
#   Catch-all globs are legit for R2/R3 (`R3 **` is a last-resort floor). `dir/**` and `*/**` are legit: they match what they say.
# Class of the change set = the MAXIMUM class over its files. Rules in code, not in the table:
#   (a) renames/copies classify the source AND the destination path; (b) a deleted file is classified by its old path;
#   (c) floored at R2: a mode change between two regular modes; any mode other than 100644 or 100755 on either side
#       (symlink 120000, submodule 160000, other odd modes); an added or deleted file with mode 100755; a type change (T) or an
#       unmerged entry (U). An added or deleted regular file (100644) and an unchanged 100755 file are NOT floored;
#   (d) an empty change set is R2; a quoted (unusual-character) path is unquoted best-effort and floored at R2;
#   (h) a path that is not normalized (a `..` or `.` segment, an empty segment `//`, or a leading `/`) is untrusted: floored at R2
#       with a warning on stderr, never R0/R1 (a higher class is kept). Hidden names such as `.bruno/` are normal paths;
#   (e) unreadable input or an internal error -> `tier=R2`, a warning on stderr and exit 0 (falls back to today's CI);
#       `--strict` exits 2 instead; (f) `--min` raises the floor; (g) an invalid table line is skipped with a warning and the
#       result cannot be lower than R2 (`--strict`: exit 2). A missing/unreadable table is R2 (`--strict`: exit 2); an empty one is R2.
# Lint notes (--lint-table): a rule `R<a> dir/**` or `R<a> dir/` matches every path whose text starts with `dir/`. A later rule
#   `R<b> g` with a different class <b> is therefore unreachable when the literal text of `g` before its first `*` or `?` starts with
#   `dir/` (or with `dir/` itself, for `**`). Only that simple shadowing is checked; the classification itself is exact.
# Cost: one awk pass over the table and one over the change set; no process per file or per rule.
set -uo pipefail
die() { echo "ci-tier: $1" >&2; exit 2; }
usage() { die "uso: ci-tier.sh --table <archivo> (--names <archivo> | --git <rev-a> <rev-b>) [--min R<n>] [--explain] [--strict] | --table <archivo> --lint-table [--strict]"; }
table=""; names=""; ga=""; gb=""; min=0; explain=0; strict=0; lint=0
while [ $# -gt 0 ]; do
  case "$1" in
    --table) [ $# -ge 2 ] || usage; table=$2; shift 2 ;;
    --names) [ $# -ge 2 ] || usage; names=$2; shift 2 ;;
    --git) [ $# -ge 3 ] || usage; ga=$2; gb=$3; shift 3 ;;
    --min) [ $# -ge 2 ] || usage; case "$2" in R[0-3]) min=${2#R} ;; *) die "--min espera R0..R3, no '$2'" ;; esac; shift 2 ;;
    --explain) explain=1; shift ;;
    --strict) strict=1; shift ;;
    --lint-table) lint=1; shift ;;
    *) usage ;;
  esac
done
[ -n "$table" ] || usage
if [ "$lint" = 1 ]; then
  [ -z "$names$ga" ] || usage
  [ -r "$table" ] && [ ! -d "$table" ] || die "tabla ilegible: $table"
else
  { [ -n "$names" ] && [ -z "$ga" ]; } || { [ -z "$names" ] && [ -n "$ga" ]; } || usage
  for rv in "$ga" "$gb"; do case "$rv" in -*) die "revision no valida (empieza por '-'): $rv" ;; esac; done
fi

fail=0
warn() { echo "ci-tier: $1" >&2; fail=1; }
tier=2
finish() { # finish <tier-number>: apply --min and print; strict + any failure => rc 2
  local t=$1; [ "$t" -ge "$min" ] || t=$min
  echo "tier=R$t"
  if [ "$strict" = 1 ] && [ "$fail" = 1 ]; then exit 2; fi
  exit 0
}
T=$(mktemp -d "${TMPDIR:-/tmp}/ci-tier.XXXXXX") || { echo "tier=R2"; echo "ci-tier: sin directorio temporal" >&2; [ "$strict" = 1 ] && exit 2; exit 0; }
trap 'rm -rf "$T"' EXIT

if [ "$lint" = 1 ]; then
  cat > "$T/lint.awk" <<'AWK'
# prefix(g): the directory prefix a rule covers entirely (`dir/**` -> `dir/`, `dir/` -> `dir/`, `**` -> ""); cover = 0 when it covers no whole directory
function prefix(g) {
  cover = 0
  if (g == "**") { cover = 1; return "" }
  if (substr(g, length(g) - 2) == "/**") { p = substr(g, 1, length(g) - 2); if (p !~ /[*?]/) { cover = 1; return p } }
  if (substr(g, length(g)) == "/" && g !~ /[*?]/) { cover = 1; return g }
  return ""
}
BEGIN { FS = "\t"; n = 0; findings = 0 }
{
  sub(/\r$/, ""); gsub(/^[ \t]+|[ \t]+$/, "")
  if ($0 == "" || substr($0, 1, 1) == "#") next
  k = split($0, f, /[ \t]+/)
  if (k != 2 || f[1] !~ /^R[0-3]$/) next
  g = f[2]
  if (g ~ /^\// || g ~ /[][{}\\!]/ || g ~ /\*\*\*/ || g ~ /\*\*\/$/) next
  if (f[1] ~ /^R[01]$/ && g ~ /^\*\*/ && g ~ /^[*\/]+$/) next
  n++; cls[n] = substr(f[1], 2); gl[n] = g; ln[n] = FNR
}
END {
  for (j = 1; j <= n; j++) {
    lit = gl[j]; if (match(lit, /[*?]/)) lit = substr(lit, 1, RSTART - 1)
    for (i = 1; i < j; i++) {
      if (cls[i] == cls[j]) continue
      p = prefix(gl[i]); if (cover == 0) continue
      if (substr(lit, 1, length(p)) == p) {
        findings++
        printf "ci-tier: aviso: regla %d (linea %d: R%s %s) inalcanzable: la regla anterior %d (linea %d: R%s %s) casa antes todas sus rutas\n", j, ln[j], cls[j], gl[j], i, ln[i], cls[i], gl[i] > "/dev/stderr"
        break
      }
    }
  }
  print findings + 0
}
AWK
  nf=$(awk -f "$T/lint.awk" "$table") || die "fallo interno del lint"
  if [ "$strict" = 1 ] && [ "${nf:-0}" != 0 ]; then exit 1; fi
  exit 0
fi

if [ ! -r "$table" ] || [ -d "$table" ]; then warn "tabla ausente o ilegible: $table"; finish 2; fi
if [ -n "$ga" ]; then
  # -M: without it a rename shows as D+A; the result is the same, because each path is classified by the same rules (a) and (b).
  if ! git -c core.quotePath=false diff --raw -M "$ga" "$gb" > "$T/names" 2> "$T/git.err"; then
    warn "git diff fallo: $(head -1 "$T/git.err")"; finish 2
  fi
  names=$T/names
elif [ ! -r "$names" ] || [ -d "$names" ]; then warn "entrada ilegible: $names"; finish 2; fi

# Pass 1 compiles the table into awk source (one regex LITERAL per rule: awk compiles literals once; dynamic regexes are recompiled and thrash its cache).
cat > "$T/tab.awk" <<'AWK'
function g2re(g,   i, c, re, n) {
  re = "^"; i = 1; n = length(g)
  while (i <= n) {
    c = substr(g, i, 1)
    if (c == "*") {
      if (substr(g, i, 2) == "**") {
        if (substr(g, i + 2, 1) == "/") { re = re "(.*\\/)?"; i += 3 } else { re = re ".*"; i += 2 }
      } else { re = re "[^\\/]*"; i++ }
    } else if (c == "?") { re = re "[^\\/]"; i++ }
    else if (c == "/") { re = re "\\/"; i++ }
    else if (index(".+()^$|", c) > 0) { re = re "\\" c; i++ }
    else { re = re c; i++ }
  }
  if (substr(g, n, 1) != "/") re = re "$"
  return re
}
function q(s) { gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); return s }
BEGIN {
  FS = "\t"; ln = 0; invalid = 0
  print "function rules(p) {" > prog
  while ((getline line < table) > 0) {
    ln++; sub(/\r$/, "", line); gsub(/^[ \t]+|[ \t]+$/, "", line)
    if (line == "" || substr(line, 1, 1) == "#") continue
    n = split(line, f, /[ \t]+/)
    if (n != 2 || f[1] !~ /^R[0-3]$/ || f[2] ~ /^\// || f[2] ~ /[][{}\\!]/ || f[2] ~ /\*\*\*/ || f[2] ~ /\*\*\/$/ || (f[1] ~ /^R[01]$/ && f[2] ~ /^\*\*/ && f[2] ~ /^[*\/]+$/)) {
      invalid++; print "ci-tier: linea de tabla invalida (" ln "): " line > "/dev/stderr"; continue
    }
    printf "  if (p ~ /%s/) { C_CLS = %d; C_RULE = \"%d:%s\"; return }\n", g2re(f[2]), substr(f[1], 2), ln, q(line) > prog
  }
  print "  C_CLS = 2; C_RULE = \"no-match\"\n}" > prog
  close(prog); print invalid
}
AWK
inv=$(awk -v table="$table" -v prog="$T/rules.awk" -f "$T/tab.awk") || { warn "fallo interno al compilar la tabla"; finish 2; }
cat > "$T/prog.awk" <<'AWK'
function unquote(p,   o, i, c, d) {
  p = substr(p, 2, length(p) - 2); o = ""
  for (i = 1; i <= length(p); i++) {
    c = substr(p, i, 1)
    if (c == "\\" && i < length(p)) { i++; d = substr(p, i, 1); o = o (d == "t" ? "\t" : (d == "n" ? "\n" : d)) } else o = o c
  }
  return o
}
function badmode(m) { return m != "000000" && m != "100644" && m != "100755" }
function visit(p, floor) {
  if (p == "") { unparsed++; return }
  if (substr(p, 1, 1) == "\"" && length(p) >= 2 && substr(p, length(p), 1) == "\"") { p = unquote(p); if (floor < 2) floor = 2 }
  if (p ~ /^\// || p ~ /\/\// || p ~ /(^|\/)\.\.?(\/|$)/) {
    if (floor < 2) floor = 2
    print "ci-tier: ruta no normalizada (.., ., // o inicial /), minimo R2: " p > "/dev/stderr"
  }
  rules(p)
  if (C_CLS < floor) { C_CLS = floor; C_RULE = C_RULE " +floor" }
  files++
  if (explain) print "R" C_CLS "\t" p "\t" C_RULE > "/dev/stderr"
  if (C_CLS > max) { max = C_CLS; dpath = p; drule = C_RULE }
}
BEGIN { FS = "\t"; max = -1; files = 0; unparsed = 0 }
{
  sub(/\r$/, "", $0)
  if ($0 == "") next
  floor = 0
  if (substr($0, 1, 1) == ":") {
    if (split(substr($1, 2), h, " ") != 5) { unparsed++; next }
    om = h[1]; nm = h[2]; st = substr(h[5], 1, 1); p1 = $2; p2 = $3
    if (om != nm && om != "000000" && nm != "000000") floor = 2
    if (badmode(om) || badmode(nm)) floor = 2
    if ((om == "000000" || nm == "000000") && (om == "100755" || nm == "100755")) floor = 2
  } else { st = substr($1, 1, 1); p1 = $2; p2 = $3 }
  if (st == "T" || st == "U") floor = 2
  if (st !~ /^[AMDTRCU]$/) { unparsed++; floor = 2 }
  if (st == "R" || st == "C") { if (p2 == "") { unparsed++; floor = 2 } else visit(p2, floor) }
  visit(p1, floor)
}
END {
  if (files == 0) { max = 2; dpath = "(empty change set)"; drule = "empty" }
  if (explain) print "driver\tR" max "\t" dpath "\t" drule > "/dev/stderr"
  print max "\t" unparsed
}
AWK
out=$(awk -v explain="$explain" -f "$T/rules.awk" -f "$T/prog.awk" "$names") || { warn "fallo interno de awk"; finish 2; }
IFS=$'\t' read -r t unp <<EOF2
$(printf '%s\n' "$out" | tail -1)
EOF2
case "$t" in 0|1|2|3) : ;; *) warn "salida interna inesperada"; finish 2 ;; esac
[ "${inv:-0}" = 0 ] || { warn "$inv linea(s) de tabla invalida(s): resultado minimo R2"; [ "$t" -ge 2 ] || t=2; }
[ "${unp:-0}" = 0 ] || { warn "$unp entrada(s) ilegible(s): resultado minimo R2"; [ "$t" -ge 2 ] || t=2; }
finish "$t"
