#!/usr/bin/env bash
# Tests for ci-tier.sh and ci-tier-golden.sh (risk-class classifier). No network, no machine paths: fixture repos live in a unique temp dir removed on exit.
# Vendored: identical copy in every repo that carries it. Usage: bash .github/scripts/ci-tier.test.sh   (CI_TIER_PERF_MAX_S overrides the performance ceiling)
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1: expected='$2' actual='$3'"; }
eq()  { [ "$2" = "$3" ] && ok || bad "$1" "$2" "$3"; }
has() { case "$3" in *"$2"*) ok ;; *) bad "$1" "contains '$2'" "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1" "lacks '$2'" "$3" ;; *) ok ;; esac; }
T=$(mktemp -d "${TMPDIR:-/tmp}/ci-tier-test.XXXXXX"); trap 'rm -rf "$T"' EXIT
C="$SD/ci-tier.sh"; G="$SD/ci-tier-golden.sh"
# run <args...>: stdout in $OUT, stderr in $ERR, rc in $RC
run() { OUT=$(bash "$C" "$@" 2>"$T/err"); RC=$?; ERR=$(cat "$T/err"); }
w() { printf '%s' "$2" > "$T/$1"; }                         # w <name> <exact content>
# raw <status> <omode> <nmode> <path> [path2] -> one `git diff --raw` line
raw() { if [ -n "${5:-}" ]; then printf ':%s %s 1111111 2222222 %s\t%s\t%s\n' "$2" "$3" "$1" "$4" "$5"; else printf ':%s %s 1111111 2222222 %s\t%s\n' "$2" "$3" "$1" "$4"; fi; }
mod() { raw M 100644 100644 "$1"; }
tier_of() { # tier_of <table-name> <names-name> [extra args] -> prints the tier
  local t=$1 n=$2; shift 2; run --table "$T/$t" --names "$T/$n" "$@"; printf '%s' "$OUT"; }

TAB=$'R3 pay/**\nR3 db/migrate/\nR3 docs/secret/**\nR0 docs/**\nR1 spec/*.rb\nR1 **/*.snap\nR1 tool?.sh\nR0 a/**/z.md\nR1 cfg/v1.0+x(1)|y.txt\nR3 **/secret.rb\n'
w t "$TAB"

# --- precedence: first matching rule wins, order matters ---
w n1 "$(mod docs/secret/key.md)"; eq "first match: R3 beats later R0" "tier=R3" "$(tier_of t n1)"
w t_rev $'R0 docs/**\nR3 docs/secret/**\n'; eq "first match: earlier R0 shadows later R3 (documented footgun)" "tier=R0" "$(tier_of t_rev n1)"
w n2 "$(mod docs/readme.md)"; eq "R0 rule" "tier=R0" "$(tier_of t n2)"
# --- no match -> R2 ---
w n3 "$(mod src/app.rb)"; eq "no match -> R2" "tier=R2" "$(tier_of t n3)"
# --- PR = max of its files ---
w n4 "$(mod docs/a.md; mod spec/a.rb; mod src/x.rb)"; eq "max of R0,R1,R2" "tier=R2" "$(tier_of t n4)"
w n5 "$(mod docs/a.md; mod spec/a.rb; mod pay/charge.rb; mod src/x.rb)"; eq "max with an R3 among them" "tier=R3" "$(tier_of t n5)"
w n6 "$(mod docs/a.md; mod spec/a.rb)"; eq "max of R0,R1 -> R1" "tier=R1" "$(tier_of t n6)"
# --- globs ---
w n "$(mod spec/a.rb)"; eq "* matches a file name" "tier=R1" "$(tier_of t n)"
w n "$(mod spec/sub/a.rb)"; eq "* does not cross /" "tier=R2" "$(tier_of t n)"
w n "$(mod x.snap)"; eq "**/x matches at the root" "tier=R1" "$(tier_of t n)"
w n "$(mod a/b/c/d.snap)"; eq "**/x matches at depth" "tier=R1" "$(tier_of t n)"
w n "$(mod docs/a/b/c.md)"; eq "dir/** matches everything inside" "tier=R0" "$(tier_of t n)"
w n "$(mod docs)"; eq "dir/** does not match the bare name" "tier=R2" "$(tier_of t n)"
w n "$(mod tool1.sh)"; eq "? matches one char" "tier=R1" "$(tier_of t n)"
w n "$(mod tool12.sh)"; eq "? does not match two" "tier=R2" "$(tier_of t n)"
w n "$(mod tool/.sh)"; eq "? does not match /" "tier=R2" "$(tier_of t n)"
w n "$(mod db/migrate/20250101_x.rb)"; eq "trailing / = directory prefix" "tier=R3" "$(tier_of t n)"
w n "$(mod db/migrate.rb)"; eq "directory prefix needs the slash" "tier=R2" "$(tier_of t n)"
w n "$(mod a/z.md)"; eq "a/**/z.md matches a/z.md" "tier=R0" "$(tier_of t n)"
w n "$(mod a/b/c/z.md)"; eq "a/**/z.md matches deeper" "tier=R0" "$(tier_of t n)"
w n "$(mod b/a/z.md)"; eq "anchored at the root" "tier=R2" "$(tier_of t n)"
w n "$(mod cfg/v1.0+x\(1\)\|y.txt)"; eq "regex metacharacters are literal" "tier=R1" "$(tier_of t n)"
w n "$(mod cfg/v1X0+x\(1\)\|y.txt)"; eq ". is not a wildcard" "tier=R2" "$(tier_of t n)"
w n "$(mod src/secret.rb)"; eq "**/secret.rb deep" "tier=R3" "$(tier_of t n)"
w n "$(mod Docs/a.md)"; eq "case-sensitive" "tier=R2" "$(tier_of t n)"
# --- renames/copies: source AND destination ---
w n "$(raw R100 100644 100644 pay/charge.rb docs/charge.md)"; eq "rename critical -> light rises (R3)" "tier=R3" "$(tier_of t n)"
w n "$(raw R090 100644 100644 docs/a.md pay/a.rb)"; eq "rename light -> critical (R3)" "tier=R3" "$(tier_of t n)"
w n "$(raw C100 100644 100644 pay/a.rb docs/a.md)"; eq "copy from critical (R3)" "tier=R3" "$(tier_of t n)"
w n "$(raw R100 100644 100644 docs/a.md docs/b.md)"; eq "rename within R0 stays R0" "tier=R0" "$(tier_of t n)"
w n "$(printf 'R100\tpay/a.rb\tdocs/a.md\n')"; eq "name-status rename: both paths" "tier=R3" "$(tier_of t n)"
# --- deletes by old path ---
w n "$(raw D 100644 000000 pay/old.rb)"; eq "deleted critical file -> R3" "tier=R3" "$(tier_of t n)"
w n "$(raw D 100644 000000 docs/old.md)"; eq "deleted R0 file is not floored by its mode" "tier=R0" "$(tier_of t n)"
w n "$(raw A 000000 100644 docs/new.md)"; eq "added regular file is not a mode change" "tier=R0" "$(tier_of t n)"
# --- modes, symlinks, submodules ---
w n "$(raw M 100644 100755 docs/a.md)"; eq "mode change floors R0 at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw M 100644 100755 pay/a.rb)"; eq "mode change never lowers R3" "tier=R3" "$(tier_of t n)"
w n "$(raw A 000000 120000 docs/link)"; eq "new symlink floors R0 at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw M 120000 120000 spec/link.rb)"; eq "modified symlink floors R1 at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw D 120000 000000 docs/link)"; eq "deleted symlink floors at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw M 160000 160000 docs/sub)"; eq "submodule bump floors R0 at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw T 100644 120000 docs/a.md)"; eq "type change floors at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw R100 100644 100755 docs/a.md docs/b.md)"; eq "rename with mode change floors at R2" "tier=R2" "$(tier_of t n)"
# --- empty / missing / empty table ---
w n ""; run --table "$T/t" --names "$T/n"; eq "empty change set -> R2" "tier=R2" "$OUT"; eq "empty change set rc 0" 0 $RC
w n "$(printf '\n\n')"; eq "only blank lines -> R2" "tier=R2" "$(tier_of t n)"
run --table "$T/t" --names "$T/n" --strict; eq "empty change set --strict rc 0 (not a failure)" 0 $RC
w n2 "$(mod docs/a.md)"
run --table "$T/absent" --names "$T/n2"; eq "missing table -> R2" "tier=R2" "$OUT"; eq "missing table rc 0 by default" 0 $RC; has "missing table warns" "tabla ausente" "$ERR"
run --table "$T/absent" --names "$T/n2" --strict; eq "missing table --strict rc 2" 2 $RC; eq "--strict still prints R2" "tier=R2" "$OUT"
w tempty ""; run --table "$T/tempty" --names "$T/n2"; eq "empty table -> R2" "tier=R2" "$OUT"; eq "empty table rc 0" 0 $RC
w tcomm $'# nothing\n\n   \n'; eq "comment-only table -> R2" "tier=R2" "$(tier_of tcomm n2)"
run --table "$T/t" --names "$T/absent"; eq "unreadable names -> R2, rc 0" "tier=R2" "$OUT"; eq "unreadable names rc" 0 $RC
run --table "$T/t" --names "$T/absent" --strict; eq "unreadable names --strict rc 2" 2 $RC
# --- invalid table lines ---
for bl in 'R4 docs/**' 'r1 docs/**' 'R1' 'R1 a b' 'R1 /abs/x' 'R1 a{b,c}' 'R1 a[bc]' 'R1 a\b' 'R1 !a' 'R1 a***b' 'X docs/**' 'R1 docs/** # why'; do
  w tbad "$(printf '%s\nR0 docs/**\n' "$bl")"
  run --table "$T/tbad" --names "$T/n2"; eq "invalid line '$bl': result floored at R2" "tier=R2" "$OUT"; eq "invalid line '$bl': rc 0 by default" 0 $RC; has "invalid line '$bl': warns" "invalida" "$ERR"
  run --table "$T/tbad" --names "$T/n2" --strict; eq "invalid line '$bl': --strict rc 2" 2 $RC
done
w tbad $'R9 x\nR3 pay/**\n'; w n "$(mod pay/a.rb)"; eq "invalid line is skipped, the others still apply (R3 stays R3)" "tier=R3" "$(tier_of tbad n)"
w tcr $'# c\r\nR0 docs/**\r\n'; eq "CRLF table accepted" "tier=R0" "$(tier_of tcr n2)"
w tsp $'  R0\t  docs/**  \n'; eq "surrounding whitespace and tabs accepted" "tier=R0" "$(tier_of tsp n2)"
# --- --min ---
eq "--min raises" "tier=R3" "$(tier_of t n2 --min R3)"; eq "--min never lowers" "tier=R0" "$(tier_of t n2 --min R0)"
eq "--min applies on failure too" "tier=R3" "$(run --table "$T/absent" --names "$T/n2" --min R3; printf '%s' "$OUT")"
run --table "$T/t" --names "$T/n2" --min R7; eq "--min with a bad value rc 2" 2 $RC
# --- name-status without modes ---
w n "$(printf 'M\tdocs/a.md\nA\tspec/x.rb\nD\tpay/gone.rb\n')"; eq "name-status input" "tier=R3" "$(tier_of t n)"
w n "$(printf 'T\tdocs/a.md\n')"; eq "name-status type change floors" "tier=R2" "$(tier_of t n)"
w n "$(printf 'Z\tdocs/a.md\n')"; run --table "$T/t" --names "$T/n"; eq "unknown status floors at R2" "tier=R2" "$OUT"; has "unknown status warns" "ilegible" "$ERR"
w n "not a diff line"; eq "garbage line -> R2" "tier=R2" "$(tier_of t n)"
w n "$(printf 'R100\tdocs/a.md\n')"; eq "rename without a destination floors" "tier=R2" "$(tier_of t n)"
w n "$(printf '%s\n' ':100644 100644 1 2 M' )"; eq "raw line without a path -> R2" "tier=R2" "$(tier_of t n)"
w n "$(printf '"docs/we\\tird.md"\n' | sed 's/^/M\t/')"; eq "quoted path is unquoted and floored at R2" "tier=R2" "$(tier_of t n)"
# --- explain ---
w n "$(mod docs/a.md; mod pay/x.rb; mod src/q.rb; raw M 100644 100755 docs/b.md)"
run --table "$T/t" --names "$T/n" --explain
eq "explain: stdout stays machine-clean" "tier=R3" "$OUT"
has "explain: R0 line" $'R0\tdocs/a.md\t4:R0 docs/**' "$ERR"
has "explain: R3 line" $'R3\tpay/x.rb\t1:R3 pay/**' "$ERR"
has "explain: no-match line" $'R2\tsrc/q.rb\tno-match' "$ERR"
has "explain: mode floor annotated" $'R2\tdocs/b.md\t4:R0 docs/** +floor' "$ERR"
has "explain: driver names the file that set the max" $'driver\tR3\tpay/x.rb\t1:R3 pay/**' "$ERR"
run --table "$T/t" --names "$T/n"; hasnt "no explain without the flag" "driver" "$ERR"
# --- argument handling ---
run; eq "no args rc 2" 2 $RC
run --table "$T/t"; eq "no input rc 2" 2 $RC
run --table "$T/t" --names "$T/n" --git a b; eq "both inputs rc 2" 2 $RC
run --table "$T/t" --names "$T/n" --bogus; eq "unknown arg rc 2" 2 $RC
run --table "$T/t" --git onlyone; eq "--git needs two revs rc 2" 2 $RC

# --- git: fixture repos, merge commit, shallow clone, no network ---
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
R=$T/origin; mkdir -p "$R"; git -C "$R" init -q -b main
git() { command git -C "$R" "$@"; }
mkdir -p "$R/pay" "$R/docs" "$R/src"; printf 'a\n' > "$R/pay/charge.rb"; printf 'a\n' > "$R/docs/a.md"; printf 'a\n' > "$R/src/x.rb"; printf 'a\n' > "$R/docs/big.md"
git add -A; git commit -q -m base
git checkout -q -b feature; git mv pay/charge.rb docs/charge.md; git commit -q -m rename
git checkout -q main; printf 'b\n' > "$R/src/x.rb"; git commit -qam main-change
git merge -q --no-ff feature -m merge 2>/dev/null || { echo "fixture merge failed"; FAIL=$((FAIL+1)); }
S=$T/shallow; command git clone -q --depth 2 "file://$R" "$S" 2>/dev/null
eq "fixture: clone is shallow" "true" "$(command git -C "$S" rev-parse --is-shallow-repository)"
OUT=$(cd "$S" && bash "$C" --table "$T/t" --git HEAD^1 HEAD 2>"$T/err"); RC=$?
eq "shallow merge-commit diff: rename from critical path -> R3" "tier=R3" "$OUT"; eq "shallow rc" 0 $RC
printf 'R0 docs/**\nR1 src/**\n' > "$T/tlight"
OUT=$(cd "$S" && bash "$C" --table "$T/tlight" --git HEAD^1 HEAD --explain 2>&1); has "git mode: rename classified by source (no-match -> R2)" $'R2\tpay/charge.rb\tno-match' "$OUT"; has "git mode: rename classified by destination" $'R0\tdocs/charge.md' "$OUT"
OUT=$(cd "$S" && bash "$C" --table "$T/tlight" --git HEAD HEAD 2>/dev/null); eq "same rev (empty diff) -> R2" "tier=R2" "$OUT"
OUT=$(cd "$S" && bash "$C" --table "$T/t" --git nosuchrev HEAD 2>"$T/err"); RC=$?; eq "bad rev -> R2 rc 0" "tier=R2" "$OUT"; eq "bad rev rc" 0 $RC
(cd "$S" && bash "$C" --table "$T/t" --git nosuchrev HEAD --strict >/dev/null 2>&1); eq "bad rev --strict rc 2" 2 $?
# a table/script change in the PR does not matter to the classifier: it only reads the table file it is given
command git -C "$S" log -1 --format=%P | wc -w | tr -d ' ' | { read -r np; eq "fixture: HEAD is a merge commit" 2 "$np"; }
# symlink and mode changes through real git
git checkout -q -b modes main~0 2>/dev/null; ln -s a.md "$R/docs/link"; chmod +x "$R/docs/a.md"; git add -A; git commit -q -m modes
OUT=$(cd "$R" && bash "$C" --table "$T/tlight" --git HEAD^1 HEAD 2>/dev/null); eq "real git: new symlink + chmod floor R0 files at R2" "tier=R2" "$OUT"

# --- GITHUB_OUTPUT shape ---
run --table "$T/t" --names "$T/n" --explain; eq "stdout is exactly one key=value line" 1 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')"

# --- golden runner ---
printf 'docs/a.md\tR0\nspec/a.rb\tR1\n\n# note\nsrc/x.rb\tR2\npay/a.rb\tR3\nsome dir/with space.md\tR2\n' > "$T/g_ok.tsv"
OUT=$(bash "$G" "$T/t" "$T/g_ok.tsv" 2>&1); RC=$?; eq "golden: all match rc 0" 0 $RC; has "golden: summary" "5 rutas" "$OUT"
printf 'docs/a.md\tR1\npay/a.rb\tR3\nsrc/x.rb\tR3\n' > "$T/g_bad.tsv"
OUT=$(bash "$G" "$T/t" "$T/g_bad.tsv" 2>&1); RC=$?; eq "golden: mismatch rc 1" 1 $RC
has "golden: names the path, expected and actual" "docs/a.md: esperado R1, obtenido R0" "$OUT"; has "golden: second mismatch reported too" "src/x.rb: esperado R3, obtenido R2" "$OUT"; hasnt "golden: matching path not reported" "pay/a.rb:" "$OUT"
printf 'docs/a.md\tR9\n' > "$T/g_inv.tsv"; bash "$G" "$T/t" "$T/g_inv.tsv" >/dev/null 2>&1; eq "golden: invalid class in golden rc 2" 2 $?
printf 'R9 x\n' > "$T/tbad2"; bash "$G" "$T/tbad2" "$T/g_ok.tsv" >/dev/null 2>&1; eq "golden: invalid table rc 2 (strict)" 2 $?
bash "$G" "$T/t" "$T/none.tsv" >/dev/null 2>&1; eq "golden: missing golden rc 2" 2 $?
bash "$G" >/dev/null 2>&1; eq "golden: no args rc 2" 2 $?
: > "$T/g_empty.tsv"; bash "$G" "$T/t" "$T/g_empty.tsv" >/dev/null 2>&1; eq "golden: empty golden rc 2 (nothing verified)" 2 $?

# --- point 1: globs that match everything by typo ---
w tcatch $'R0 **/\n'
run --table "$T/tcatch" --names "$T/n2"; eq "R0 **/ is an invalid line: result R2, not R0" "tier=R2" "$OUT"; eq "R0 **/ rc 0 by default" 0 $RC; has "R0 **/ warns" "invalida" "$ERR"
run --table "$T/tcatch" --names "$T/n2" --strict; eq "R0 **/ --strict rc 2" 2 $RC
for bl in 'R0 **' 'R1 **' 'R0 **/*' 'R1 **/**' 'R0 docs/**/' 'R1 **/'; do
  w tbad1 "$bl"$'\n'
  run --table "$T/tbad1" --names "$T/n2"; eq "universal or trailing **/ '$bl' is invalid: R2" "tier=R2" "$OUT"; has "'$bl' warns" "invalida" "$ERR"
  run --table "$T/tbad1" --names "$T/n2" --strict; eq "'$bl' --strict rc 2" 2 $RC
done
w tlegit $'R3 **\n'; w n "$(mod docs/a.md)"; eq "catch-all R3 ** is legit" "tier=R3" "$(tier_of tlegit n)"
run --table "$T/tlegit" --names "$T/n" --strict; eq "catch-all R3 ** --strict rc 0" 0 $RC
w tlegit2 $'R0 */**\n'; w n "$(mod docs/a.md)"; eq "R0 */** is legit (any path with a directory)" "tier=R0" "$(tier_of tlegit2 n)"
w n "$(mod readme.md)"; run --table "$T/tlegit2" --names "$T/n"; eq "R0 */** does not match a root file" "tier=R2" "$OUT"; hasnt "R0 */** no warning" "invalida" "$ERR"
# --- point 2: paths that are not normalized are untrusted: floor R2, never lowered from R3 ---
w tdot $'R0 docs/**\nR3 pay/**\n'
for p in 'docs/../x.md' 'docs//a.md' 'docs/./a.md' '/docs/a.md' 'docs/a/../b.md'; do
  w n "$(mod "$p")"; run --table "$T/tdot" --names "$T/n"; eq "unnormalized '$p' floors R0 at R2" "tier=R2" "$OUT"; has "unnormalized '$p' warns" "no normalizada" "$ERR"
done
w n "$(mod 'pay/../docs/a.md')"; eq "unnormalized path matching R3 stays R3" "tier=R3" "$(tier_of tdot n)"
w n "$(mod 'docs/a..md')"; eq "'..' inside a file name is not a segment" "tier=R0" "$(tier_of tdot n)"
w n "$(mod 'docs/.bruno/x.bru')"; eq "hidden directory is not untrusted" "tier=R0" "$(tier_of tdot n)"
w n "$(raw M 100644 100644 'docs/../a.md')"; eq "unnormalized path in raw input floors too" "tier=R2" "$(tier_of tdot n)"
w n "$(printf 'M\tdocs/../a.md\n')"; eq "unnormalized path in name-status input floors too" "tier=R2" "$(tier_of tdot n)"
# --- point 3: added/deleted 100755 and odd modes floor at R2; regular 100644 adds/deletes and unchanged 100755 do not ---
w n "$(raw A 000000 100755 docs/new.sh)"; eq "added 100755 floors R0 at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw D 100755 000000 docs/old.sh)"; eq "deleted 100755 floors R0 at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw A 000000 100664 docs/odd.md)"; eq "added file with an odd mode floors at R2" "tier=R2" "$(tier_of t n)"
w n "$(raw M 100755 100755 docs/a.md)"; eq "modified 100755 with unchanged mode stays R0" "tier=R0" "$(tier_of t n)"
w n "$(raw A 000000 100644 docs/new.md)"; eq "added 100644 stays R0" "tier=R0" "$(tier_of t n)"
w n "$(raw D 100644 000000 docs/old.md)"; eq "deleted 100644 stays R0" "tier=R0" "$(tier_of t n)"
# --- point 4: --git revisions starting with '-' are arguments, rejected with rc 2 ---
run --table "$T/t" --git --bogus HEAD; eq "--git with an option-like rev-a rc 2" 2 $RC
run --table "$T/t" --git HEAD --output=/dev/null; eq "--git with an option-like rev-b rc 2" 2 $RC
# --- point 6a: an internal awk failure is R2 (rc 0 by default), never R0 ---
FAKE=$T/fakebin; mkdir -p "$FAKE"; REAL_AWK=$(command -v awk)
printf '#!/bin/sh\nexit 1\n' > "$FAKE/awk"; chmod +x "$FAKE/awk"
OUT=$(PATH="$FAKE:$PATH" bash "$C" --table "$T/t" --names "$T/n2" 2>"$T/err"); RC=$?
eq "awk fails while compiling the table: R2" "tier=R2" "$OUT"; eq "awk compile failure rc 0" 0 $RC; has "awk compile failure warns" "fallo interno" "$(cat "$T/err")"
printf '#!/bin/sh\ncase "$*" in *prog.awk*) exit 1 ;; esac\nexec "%s" "$@"\n' "$REAL_AWK" > "$FAKE/awk"
OUT=$(PATH="$FAKE:$PATH" bash "$C" --table "$T/t" --names "$T/n2" 2>"$T/err"); RC=$?
eq "awk fails while classifying: R2, never R0" "tier=R2" "$OUT"; eq "awk classify failure rc 0" 0 $RC
OUT=$(PATH="$FAKE:$PATH" bash "$C" --table "$T/t" --names "$T/n2" --strict 2>/dev/null); RC=$?; eq "awk classify failure --strict rc 2" 2 $RC
rm -f "$FAKE/awk"
# --- point 6b: CRLF in --names classifies like LF ---
w tex $'R0 docs/a.md\n'
w nlf "$(printf 'M\tdocs/a.md\n')"; w ncr "$(printf 'M\tdocs/a.md\r\n')"
eq "LF names exact-name rule: R0" "tier=R0" "$(tier_of tex nlf)"; eq "CRLF names exact-name rule: same as LF" "tier=R0" "$(tier_of tex ncr)"
w ncr2 "$(printf ':100644 100644 1111111 2222222 M\tdocs/a.md\r\n')"; eq "CRLF raw names: same as LF" "tier=R0" "$(tier_of tex ncr2)"
w ncr3 "$(printf 'R100\tpay/a.rb\tdocs/a.md\r\n')"; eq "CRLF name-status rename: same as LF (R3)" "tier=R3" "$(tier_of t ncr3)"
# --- point 7: --lint-table flags rules shadowed by an earlier prefix rule of another class ---
w tsh $'R0 docs/**\nR3 docs/secret.md\n'
run --table "$T/tsh" --lint-table; eq "lint: shadowed rule rc 0 by default" 0 $RC; has "lint: names it as unreachable" "inalcanzable" "$ERR"; eq "lint: nothing on stdout" "" "$OUT"
run --table "$T/tsh" --lint-table --strict; eq "lint --strict rc 1" 1 $RC
w tok $'R3 docs/secret/**\nR0 docs/**\n'; run --table "$T/tok" --lint-table --strict; eq "lint: no shadowing rc 0 even with --strict" 0 $RC; hasnt "lint: no false positive" "inalcanzable" "$ERR"
w tdir $'R0 dir/\nR2 dir/sub/x.md\n'; run --table "$T/tdir" --lint-table --strict; eq "lint: directory-prefix rule shadows" 1 $RC
w tmeta $'R0 docs/**\nR3 docs/*.md\n'; run --table "$T/tmeta" --lint-table --strict; eq "lint: later glob with metacharacters but a shadowed literal prefix" 1 $RC
w tbare $'R0 docs/**\nR3 docs\n'; run --table "$T/tbare" --lint-table --strict; eq "lint: bare name 'docs' is not under docs/" 0 $RC
w tsame $'R0 docs/**\nR0 docs/a.md\n'; run --table "$T/tsame" --lint-table --strict; eq "lint: same class is not reported" 0 $RC
w tcat $'R3 **\nR0 docs/a.md\n'; run --table "$T/tcat" --lint-table --strict; eq "lint: catch-all before others shadows them" 1 $RC
w tnoshadow $'R0 docs/**\nR3 pay/x\n'; run --table "$T/tnoshadow" --lint-table --strict; eq "lint: no shadowing across prefixes" 0 $RC
run --table "$T/tsh" --lint-table --names "$T/n2"; eq "lint with --names is a usage error rc 2" 2 $RC
run --table "$T/absent" --lint-table; eq "lint with a missing table rc 2" 2 $RC

# --- performance: 30000 paths, ~150 rules, one awk pass ---
{ i=0; while [ $i -lt 120 ]; do printf 'R1 area%d/**/*.snap\nR3 svc%d/pay/**\n' $i $i; i=$((i+1)); done; printf 'R0 docs/**\nR1 spec/**\n'; } > "$T/tperf"
awk 'BEGIN { for (i = 0; i < 30000; i++) { d = i % 200; printf ":100644 100644 1111111 2222222 M\tsrc/pkg%d/mod%d/file%d.rb\n", d, i % 37, i } }' > "$T/nperf"
s=$(date +%s); run --table "$T/tperf" --names "$T/nperf"; e=$(date +%s)
eq "perf: 30000 files, no match -> R2" "tier=R2" "$OUT"
max=${CI_TIER_PERF_MAX_S:-10}; el=$((e-s)); [ "$el" -le "$max" ] && ok || bad "perf: 30000 files in <= ${max}s" "<=$max" "$el"
echo "ci-tier perf: 30000 files, $(wc -l < "$T/tperf" | tr -d ' ') rules: ${el}s (ceiling ${max}s)"
awk 'BEGIN { for (i = 0; i < 30000; i++) printf ":100644 100644 1111111 2222222 M\tdocs/d%d/f%d.md\n", i % 50, i }' > "$T/nperf2"; printf 'src/z.rb\n' > /dev/null
{ awk 'BEGIN { print ":100644 100644 1111111 2222222 M\tsvc7/pay/late.rb" }'; cat "$T/nperf2"; } > "$T/nperf3"
run --table "$T/tperf" --names "$T/nperf3"; eq "perf: a single R3 file among 30000 is found" "tier=R3" "$OUT"

echo "ci-tier.test: $PASS ok, $FAIL failures"; [ "$FAIL" -eq 0 ]
