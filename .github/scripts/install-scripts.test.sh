#!/usr/bin/env bash
# D-14: selección de arquitectura de install-7zip.sh e install-libvips.sh, sin descargar ni usar sudo. EXIT 0 = todo verde.
# RUN_NET=1 además descarga los dos tarballs de 7-Zip y comprueba que su SHA-256 coincide con el fijado (necesita red; opcional).
set -uo pipefail
cd "$(dirname "$0")"
FAIL=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; FAIL=1; }
z() { UNAME_M=$1 SEVENZIP_DRY_RUN=1 bash install-7zip.sh 2>&1; }
out=$(z x86_64); grep -q 'linux-x64.tar.xz' <<<"$out" && grep -q 'sha256=2b539cf0' <<<"$out" && ok "7zip x86_64 -> tarball x64 y SHA fijado de siempre" || ko "7zip x86_64"
out=$(z aarch64); grep -q 'linux-arm64.tar.xz' <<<"$out" && grep -q 'sha256=edcc408a' <<<"$out" && ok "7zip aarch64 -> tarball arm64 y su SHA" || ko "7zip aarch64"
# SHA-256 COMPLETOS (el prefijo no basta: un valor alterado en el resto pasaria). Verificados contra el tarball oficial 7z2606 el 18-dic (RUN_NET=1 los vuelve a descargar).
out=$(z x86_64); [ "$(sed -n 's/^sha256=//p' <<<"$out")" = 2b539cf067b2ad48e1baa5093dbaa8818b73542d1222a0ffde9dc5f2922ea62e ] && ok "7zip x64: SHA-256 completo" || ko "7zip x64: SHA-256 completo"
out=$(z aarch64); [ "$(sed -n 's/^sha256=//p' <<<"$out")" = edcc408aacce77da5223728f2eceb5e9f6dc713b8a9df934ad21e2a7f7560627 ] && ok "7zip arm64: SHA-256 completo" || ko "7zip arm64: SHA-256 completo"
out=$(z arm64); grep -q 'linux-arm64' <<<"$out" && ok "7zip arm64 (macOS/alias) -> arm64" || ko "7zip arm64"
out=$(z riscv64); [ $? != 0 ] && grep -q 'No pinned 7-Zip' <<<"$out" && ok "7zip riscv64 -> falla con mensaje" || ko "7zip riscv64"
h() { UNAME_M=$1 LIBVIPS_PRINT_HOSTS=1 bash install-libvips.sh | tr '\n' ' '; }
[ "$(h x86_64)" = "azure.archive.ubuntu.com archive.ubuntu.com security.ubuntu.com " ] && ok "libvips x86_64: lista de hosts idéntica a la de siempre" || ko "libvips x86_64 hosts"
[ "$(h aarch64)" = "azure.archive.ubuntu.com archive.ubuntu.com security.ubuntu.com ports.ubuntu.com " ] && ok "libvips aarch64: añade ports.ubuntu.com" || ko "libvips aarch64 hosts"
if [ "${RUN_NET:-0}" = 1 ]; then
  for a in x86_64:x64 aarch64:arm64; do
    m=${a%%:*}; n=${a##*:}; want=$(z "$m" | sed -n 's/^sha256=//p'); url=$(z "$m" | sed -n 's/^url=//p')
    got=$(curl -fsSL "$url" | shasum -a 256 | cut -d' ' -f1)
    [ "$got" = "$want" ] && ok "red: SHA-256 de $n coincide con el fijado" || ko "red: SHA-256 de $n ($got != $want)"
  done
fi
exit $FAIL
