#!/usr/bin/env bash
# Construye LOCALMENTE la imagen horneada de CI de standar-api (T-02). APAGADO por defecto y SIN publicar:
# no hace push, no toca ECR ni ningun registro, no firma nada. Imprime el digest local para que el dueno lo
# revise antes de cualquier publicacion (accion del dueno, ver docs/ci.md (T-02)).
#
#   ci/image/build.sh [--arch arm64|amd64] [--tag <etiqueta-local>]
#
# La etiqueta por defecto incluye el hash del Gemfile.lock: cambia cuando cambia el lock.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
arch=arm64
tag=""
while [ $# -gt 0 ]; do
  case "$1" in
    --arch) arch=$2; shift 2 ;;
    --tag) tag=$2; shift 2 ;;
    *) echo "uso: $0 [--arch arm64|amd64] [--tag etiqueta]" >&2; exit 2 ;;
  esac
done
case "$arch" in arm64|amd64) ;; *) echo "arch no soportada: $arch" >&2; exit 2 ;; esac

lock_hash=$(shasum -a 256 "$root/Gemfile.lock" | cut -c1-12)
tag=${tag:-standar-api-ci:lock-$lock_hash-$arch}

cd "$root"
podman build --platform "linux/$arch" -f ci/image/Containerfile.ci -t "localhost/$tag" .
digest=$(podman image inspect "localhost/$tag" --format '{{.Digest}}')
echo "imagen local: localhost/$tag"
echo "digest local: $digest"
echo "NO publicada: el push a registro es accion del dueno."
