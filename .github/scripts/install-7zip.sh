#!/usr/bin/env bash
# Installs the official 7-Zip command line (7zz) as the INDEPENDENT reader of the encrypted project archive (STA-374): the specs open
# the AES-256 ZIP written by rubyzip with someone else's code, and 7-Zip is what the recipient will use. Never used by the app.
# The version and the SHA-256 are pinned (docs/spikes/sta-374-0-aes-zip.md section 6.2); the build fails when the download changes.
set -euo pipefail

version=26.06
tag=2606
# D-14: el runner puede ser x64 o arm64 (CI_ARM=on). Cada arquitectura tiene su tarball y su SHA-256 fijados; otra arquitectura falla.
# UNAME_M solo existe para la prueba de este script (install-scripts.test.sh); SEVENZIP_DRY_RUN=1 imprime URL y SHA y no descarga.
case "${UNAME_M:-$(uname -m)}" in
  x86_64 | amd64)
    arch=x64
    sha256=2b539cf067b2ad48e1baa5093dbaa8818b73542d1222a0ffde9dc5f2922ea62e # 7z2606-linux-x64.tar.xz
    ;;
  aarch64 | arm64)
    arch=arm64
    sha256=edcc408aacce77da5223728f2eceb5e9f6dc713b8a9df934ad21e2a7f7560627 # 7z2606-linux-arm64.tar.xz
    ;;
  *)
    echo "::error::No pinned 7-Zip build for architecture ${UNAME_M:-$(uname -m)}."
    exit 1
    ;;
esac
url="https://github.com/ip7z/7zip/releases/download/${version}/7z${tag}-linux-${arch}.tar.xz"
if [ "${SEVENZIP_DRY_RUN:-0}" = 1 ]; then
  echo "url=$url"
  echo "sha256=$sha256"
  exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

curl --fail --silent --show-error --location --retry 5 --retry-all-errors --retry-delay 5 --output "$work/7z.tar.xz" \
  "$url"
echo "${sha256}  $work/7z.tar.xz" | sha256sum --check --status || {
  echo '::error::The 7-Zip download does not match the pinned SHA-256.'
  exit 1
}
tar -xJf "$work/7z.tar.xz" -C "$work" 7zz
sudo install -m 0755 "$work/7zz" /usr/local/bin/7zz
7zz | head -n 2
