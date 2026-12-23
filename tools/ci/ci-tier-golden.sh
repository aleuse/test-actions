#!/usr/bin/env bash
# ci-tier-golden.sh · check a repo's ci-tiers table against a golden list of `path<TAB>expected class` lines (R0..R3).
# Usage: ci-tier-golden.sh <table> <golden.tsv>     (blank lines and `#` lines in the golden are ignored)
# Each path is classified as a plain modification (no mode change), as ci-tier.sh does, in ONE run. Every mismatch is printed as
#   `<path>: esperado R<x>, obtenido R<y> (<line>:<rule>)`.
# Exit: 0 all match; 1 at least one mismatch; 2 usage, unreadable/empty golden, invalid class, or invalid table (ci-tier.sh --strict).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
die() { echo "ci-tier-golden: $1" >&2; exit 2; }
[ $# -eq 2 ] || die "uso: ci-tier-golden.sh <tabla> <golden.tsv>"
table=$1; golden=$2
[ -r "$table" ] || die "tabla ilegible: $table"
[ -r "$golden" ] || die "golden ilegible: $golden"
T=$(mktemp -d "${TMPDIR:-/tmp}/ci-tier-golden.XXXXXX") || die "sin directorio temporal"; trap 'rm -rf "$T"' EXIT
awk -F'\t' -v pf="$T/paths" -v wf="$T/want" -v nf="$T/names" '
  { sub(/\r$/, "") }
  $0 == "" || substr($0, 1, 1) == "#" { next }
  NF != 2 || $1 == "" || $2 !~ /^R[0-3]$/ { print "ci-tier-golden: linea " NR " invalida en el golden: " $0 > "/dev/stderr"; bad = 1; next }
  { print $1 > pf; print $2 > wf; print "M\t" $1 > nf; n++ }
  END { if (bad) exit 2; if (n == 0) { print "ci-tier-golden: el golden no tiene rutas" > "/dev/stderr"; exit 2 } }
' "$golden" || exit 2
bash "$here/ci-tier.sh" --table "$table" --lint-table 2>&1 >/dev/null | sed 's/^/ci-tier-golden: /' >&2   # aviso: reglas inalcanzables (no cambia el resultado)
bash "$here/ci-tier.sh" --table "$table" --names "$T/names" --explain --strict >/dev/null 2>"$T/explain"; rc=$?
[ "$rc" -eq 0 ] || { grep -v -e '^R[0-3]	' -e '^driver	' "$T/explain" >&2; die "la tabla no es valida (rc $rc)"; }
grep '^R[0-3]	' "$T/explain" > "$T/got"
[ "$(wc -l < "$T/got" | tr -d ' ')" = "$(wc -l < "$T/want" | tr -d ' ')" ] || die "cantidad de resultados distinta de la de rutas (rutas con saltos de linea no soportadas)"
paste "$T/want" "$T/got" | awk -F'\t' -v pf="$T/paths" -v wf="$T/want" -v nf="$T/names" '
  { want = $1; got = $2; path = $3; rule = $4
    n++
    if (want != got) { printf "%s: esperado %s, obtenido %s (%s)\n", path, want, got, rule; bad++ } }
  END { if (bad) { printf "ci-tier-golden: %d de %d rutas no coinciden\n", bad, n; exit 1 } printf "ci-tier-golden: %d rutas, todas coinciden\n", n }'
