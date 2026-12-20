#!/usr/bin/env bash
# Instala el binario precompilado de gitleaks (sin contenedor, sin compilar) en $1 verificando su SHA-256 fijado.
# El tarball se conserva junto al binario y se RE-VERIFICA en cada corrida (tambien con cache de acciones caliente):
# una cache envenenada o corrupta no se ejecuta. Uso: install-gitleaks.sh <directorio>
set -euo pipefail
VERSION=8.30.1
SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb # gitleaks_8.30.1_linux_x64.tar.gz
dir=${1:?uso: install-gitleaks.sh <directorio>}
mkdir -p "$dir"
tgz=$dir/gitleaks_${VERSION}_linux_x64.tar.gz
if [ ! -f "$tgz" ]; then
  curl -fsSL --retry 3 -o "$tgz" "https://github.com/gitleaks/gitleaks/releases/download/v${VERSION}/gitleaks_${VERSION}_linux_x64.tar.gz"
fi
if ! echo "$SHA256  $tgz" | sha256sum -c -; then
  rm -f "$tgz" "$dir/gitleaks"
  echo "::error::sha256 del tarball de gitleaks no coincide (cache corrupta o envenenada): borrada" >&2
  exit 1
fi
tar -xzf "$tgz" -C "$dir" gitleaks
"$dir/gitleaks" version
