#!/usr/bin/env bash
# D-13: valida los archivos de pesos de tandas (formato, sin claves repetidas) y que aios_partition_weighted sea una particion EXACTA
# para N=8 y N=6 con ambos archivos (union = todo, sin solapes). Sin servicios. Uso: bash scripts/ci/test-tanda-weights.sh
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
P=0; F=0; ok() { P=$((P+1)); echo "ok   - $1"; }; ko() { F=$((F+1)); echo "FAIL - $1"; }
. scripts/dev/lib-partition.sh
for f in ci/tanda-weights.tsv ci/tanda-weights-fresh.tsv; do
  bad=$(grep -v '^#' "$f" | grep -v '^$' | awk -F'\t' 'NF!=3 || $1+0<=0 || $2=="" || $3==""' | wc -l | tr -d ' ')
  [ "$bad" = 0 ] && ok "$f: todas las lineas son segundos>0<TAB>crate<TAB>prueba" || ko "$f: $bad lineas mal formadas"
  dup=$(grep -v '^#' "$f" | grep -v '^$' | cut -f2,3 | sort | uniq -d | wc -l | tr -d ' ')
  [ "$dup" = 0 ] && ok "$f: sin claves (crate, prueba) repetidas" || ko "$f: $dup claves repetidas"
done
# tandas sinteticas: las ponderadas de ambos archivos + 400 sin peso
T=$(mktemp); trap 'rm -f "$T" "$T".*' EXIT
{ for f in ci/tanda-weights.tsv ci/tanda-weights-fresh.tsv; do grep -v '^#' "$f" | grep -v '^$' | awk -F'\t' '{printf "%s\td\te\t%s\n",$2,$3}'; done | sort -u
  for i in $(seq 1 400); do printf 'cr%s\td\te\tprueba_%s\n' $((i % 7)) "$i"; done; } > "$T"
total=$(wc -l < "$T" | tr -d ' ')
for w in ci/tanda-weights.tsv ci/tanda-weights-fresh.tsv; do
  for n in 8 6; do
    : > "$T.all"; for i in $(seq 1 $n); do aios_partition_weighted "$T" "$w" "$i" "$n" > "$T.p$i"; cat "$T.p$i" >> "$T.all"; done
    got=$(wc -l < "$T.all" | tr -d ' '); uniq_n=$(sort -u "$T.all" | wc -l | tr -d ' ')
    [ "$got" = "$total" ] && [ "$uniq_n" = "$total" ] && ok "$w con $n shards: particion exacta ($total tandas)" || ko "$w con $n shards: $got reparticion, $uniq_n unicas de $total"
  done
done
echo "-- $P ok, $F fallos"; [ "$F" -eq 0 ]
