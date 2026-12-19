#!/usr/bin/env bash
# CI (job build-tests): compila UNA vez los ejecutables de prueba del workspace y los empaqueta (tar.zst) con los binarios de apoyo
# (gateway, fake-provider, doble del bus, aios-test-db, aios-db-admin) para que los shards de test-integration no compilen (zstd multihilo).
# Las rutas del archivo son relativas a la raiz del repo (se extrae alli); target/ci-exes.txt lista `manifest ejecutable` absolutos,
# validos porque todos los jobs hacen checkout en la misma ruta ($GITHUB_WORKSPACE/standar-ai-os).
# Uso: pack-test-bins.sh <salida.tar.zst>
set -euo pipefail
OUT=${1:?uso: pack-test-bins.sh <salida.tar.zst>}
cd "$(dirname "$0")/../.."
ROOT=$PWD
bash scripts/dev/build-test-binaries.sh
cargo build --locked -q -p aios-bus-double -p aios-testkit --bin aios-test-db -p aios-db --bin aios-db-admin
bash scripts/dev/test-parallel.sh --emit-exes target/ci-exes.txt -- --workspace
list=$(mktemp)
awk '{print $2}' target/ci-exes.txt | sed "s#^$ROOT/##" > "$list"
# Todos los binarios de target/debug (gateway, fake-provider, scenario-provider, doble del bus, aios-test-db, stos, ...): las pruebas
# de integracion los localizan por CARGO_BIN_EXE_* o junto a su ejecutable.
find target/debug -maxdepth 1 -type f -perm -u+x ! -name '*.so' ! -name '*.d' >> "$list"
echo target/ci-exes.txt >> "$list"
sort -u "$list" -o "$list"
# Sin info de depuracion los ejecutables pasan de ~40 MB a ~4 MB (el simbolo y la linea del panic no dependen de ella): artefacto ~0,3 GB en vez de 8.
grep -v "^target/ci-exes.txt$" "$list" | xargs -P 4 -n 8 strip --strip-debug
COMP=(-I "zstd -T0 -3"); [ "${AIOS_TAR_PLAIN:-}" = 1 ] && COMP=()  # solo pruebas locales sin zstd
tar "${COMP[@]}" -cf "$OUT" -T "$list"
echo "binarios empaquetados: $(wc -l < "$list") ficheros, $(du -h "$OUT" | cut -f1)"
