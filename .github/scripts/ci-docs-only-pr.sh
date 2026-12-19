#!/usr/bin/env bash
# ci-docs-only-pr.sh · REPO PR (env) -> docs_only=true|false a stdout. Lee el diff COMPLETO del PR con `gh api` y lo pasa a ci-docs-only.sh.
# Falla cerrado: error de la API, lista truncada (el endpoint tope es 3000 archivos) o conteo distinto de changed_files => false.
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd)
no() { echo "docs_only=false"; exit 0; }
[ -n "${REPO:-}" ] && [ -n "${PR:-}" ] || no
want=$(gh api "repos/$REPO/pulls/$PR" --jq .changed_files 2>/dev/null) || no
case "$want" in '' | *[!0-9]*) no ;; esac
[ "$want" -gt 0 ] && [ "$want" -lt 3000 ] || no
rows=$(gh api --paginate "repos/$REPO/pulls/$PR/files?per_page=100" --jq '.[] | [.filename, (.previous_filename // "")] | @tsv' 2>/dev/null) || no
got=$(printf '%s\n' "$rows" | grep -c .)
[ "$got" -eq "$want" ] || no
printf '%s\n' "$rows" | tr '\t' '\n' | PATHS_FILE="${PATHS_FILE:-$SD/../ci-docs-only-paths.txt}" bash "$SD/ci-docs-only.sh"
