#!/usr/bin/env bash
# Setup helper of the CI fixer (run by the workflow, never by the agent; no secrets are present in that step). Prepares, under the directory
# given as $1 (outside the workspace): the toolchain path, the build cache directory, the cargo home dir, and the empty container image that
# run-test.sh uses (an image with no content: the toolchain and system directories are bind-mounted read-only at run time, so no image is pulled).
# usage: init-sandbox.sh <dir>        rc 0 ok . 1 failure
set -euo pipefail
dir=${1:?usage: init-sandbox.sh <dir>}
IMAGE=ci-fixer-sandbox:local
mkdir -p "$dir/cargo-home" "$dir/target"
sysroot=$(rustc --print sysroot)
[[ "$sysroot" =~ ^/[A-Za-z0-9_./-]+$ ]] || { echo "unexpected sysroot path" >&2; exit 1; }
printf '%s\n' "$sysroot" > "$dir/sysroot"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
ln -s usr/bin "$tmp/bin"; ln -s usr/sbin "$tmp/sbin"; ln -s usr/lib "$tmp/lib"; ln -s usr/lib64 "$tmp/lib64"; ln -s usr/lib32 "$tmp/lib32"
mkdir -p "$tmp/work" "$tmp/tmp" "$tmp/etc"
tar -C "$tmp" -cf - . | docker import - "$IMAGE" >/dev/null
docker image inspect "$IMAGE" >/dev/null
echo "ci-fixer sandbox ready: sysroot=$sysroot image=$IMAGE"
