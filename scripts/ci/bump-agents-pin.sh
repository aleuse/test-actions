#!/usr/bin/env bash
# Sube AIOS_AGENTS_SHA de ci/pins.env al SHA (40 hex) del squash-merge del bundle en standar-agents develop.
# Uso: scripts/ci/bump-agents-pin.sh <sha-B>; despues: scripts/ci/read-pins.sh y os.sh -p stos.
set -euo pipefail
sha=${1:?uso: bump-agents-pin.sh <sha 40 hex>}
[[ $sha =~ ^[0-9a-f]{40}$ ]] || { echo "SHA invalido" >&2; exit 2; }
f="$(dirname "$0")/../../ci/pins.env"
tmp=$(mktemp); sed "s/^AIOS_AGENTS_SHA=.*/AIOS_AGENTS_SHA=$sha/" "$f" > "$tmp" && cat "$tmp" > "$f"; rm -f "$tmp"
grep '^AIOS_AGENTS_SHA=' "$f"
