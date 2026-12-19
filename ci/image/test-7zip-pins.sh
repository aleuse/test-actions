#!/usr/bin/env bash
# Prueba de forma de la imagen de CI de api (A-3): 7-Zip por arquitectura con su SHA-256 y verificacion final con pipefail.
# Con --online re-descarga ambos tarballs y compara hashes (solo lectura). Uso: ci/image/test-7zip-pins.sh [--online]
set -uo pipefail
cd "$(dirname "$0")"; F=Containerfile.ci; FAIL=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; FAIL=1; fi; }
ck "SHA-256 fijado para x64 y arm64 (64 hex)" '[ "$(grep -Ec "^ARG SEVENZIP_SHA256_(X64|ARM64)=[0-9a-f]{64}$" $F)" = 2 ]'
ck "el tarball se elige por arquitectura (dpkg) y no esta fijo a linux-x64" 'grep -q "dpkg --print-architecture" $F && grep -q "linux-\${arch}.tar.xz" $F && ! grep -q "linux-x64.tar.xz" $F'
ck "arquitectura no soportada falla" 'grep -q "arquitectura no soportada para 7-Zip" $F'
ck "verificacion final bajo pipefail" 'grep -q "^SHELL \[\"/bin/bash\", \"-o\", \"pipefail\"" $F && [ "$(grep -n "^SHELL" $F | tail -1 | cut -d: -f1)" -lt "$(grep -n "7zz | " $F | tail -1 | cut -d: -f1)" ]'
ck "sin head/grep -q en tuberias de la verificacion (SIGPIPE)" '! sed -n "/^SHELL/,\$p" $F | grep -E "\| *(head|grep -q)"'
if [ "${1:-}" = --online ]; then
  v=$(sed -n "s/^ARG SEVENZIP_VERSION=//p" $F); t=$(sed -n "s/^ARG SEVENZIP_TAG=//p" $F)
  for pair in "X64 x64" "ARM64 arm64"; do set -- $pair
    want=$(sed -n "s/^ARG SEVENZIP_SHA256_$1=//p" $F); got=$(curl -fsSL "https://github.com/ip7z/7zip/releases/download/$v/7z$t-linux-$2.tar.xz" | shasum -a 256 | cut -d" " -f1)
    ck "hash online $1 coincide" '[ "$want" = "$got" ]'; done
fi
exit $FAIL
