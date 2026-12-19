#!/usr/bin/env bash
# Deriva del contrato plan_extract@1 entre el motor y Rails: compara la copia vendorizada (contracts/rails/plans/) con el esquema
# del checkout de standar-api indicado (STANDAR_API_REPO, por defecto el repo hermano ../standar-api) en la rama/ref de
# RAILS_REF (por defecto origin/develop-avance). Sin checkout, sale 0 con aviso (la prueba rails_contract ya fija el sha256).
#   --update   reescribe la copia y el .SOURCE (RAILS_BRANCH, RAILS_SHA, SCHEMA_SHA256) con el esquema de ese ref.
#   --check-merged   falla (rc 1) si el pin RAILS_SHA no es ancestro de RAILS_REF: el pin apunta a una rama de Rails aun no mergeada en la rama
#                    de destino. Usalo en el gate del PR hacia develop; tras el merge de Rails: RAILS_REF=origin/develop-avance bash
#                    scripts/ci/check-rails-plan-contract.sh --update (y commitear .SOURCE + esquema).
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
repo="${STANDAR_API_REPO:-$here/../standar-api}"
ref="${RAILS_REF:-origin/develop-avance}"
src="$here/contracts/rails/plans/plan_extract.v1.schema.SOURCE"
copy="$here/contracts/rails/plans/plan_extract.v1.schema.json"
path="$(sed -n 's/^RAILS_PATH=//p' "$src")"
if ! git -C "$repo" rev-parse --verify -q "$ref^{commit}" >/dev/null 2>&1; then
  echo "AVISO: sin checkout de standar-api en $repo ($ref): deriva NO verificada" >&2
  exit 0
fi
if [ "${1:-}" = "--check-merged" ]; then
  pin="$(sed -n 's/^RAILS_SHA=//p' "$src")"; branch="$(sed -n 's/^RAILS_BRANCH=//p' "$src")"
  if ! git -C "$repo" merge-base --is-ancestor "$pin" "$ref" 2>/dev/null; then
    echo "FALLO: el pin del esquema ($branch @ $pin) NO esta en $ref: la rama de Rails no esta mergeada. Tras el merge de Rails ejecuta: RAILS_REF=$ref bash scripts/ci/check-rails-plan-contract.sh --update, y commitea contracts/rails/plans/." >&2
    exit 1
  fi
  echo "OK: el pin $pin esta en $ref"
  exit 0
fi
sha="$(git -C "$repo" rev-parse "$ref")"
live="$(git -C "$repo" show "$ref:$path" | shasum -a 256 | cut -d' ' -f1)"
if [ "${1:-}" = "--update" ]; then
  git -C "$repo" show "$ref:$path" >"$copy"
  sed -i.bak -e "s|^RAILS_BRANCH=.*|RAILS_BRANCH=${ref#origin/}|" -e "s/^RAILS_SHA=.*/RAILS_SHA=$sha/" -e "s/^SCHEMA_SHA256=.*/SCHEMA_SHA256=$live/" "$src" && rm -f "$src.bak"
  echo "actualizado a $sha"
  exit 0
fi
pinned="$(sed -n 's/^SCHEMA_SHA256=//p' "$src")"
if [ "$live" != "$pinned" ]; then
  echo "FALLO: el esquema de Rails ($ref $sha) difiere de la copia vendorizada; ejecuta --update y revisa el motor" >&2
  exit 1
fi
echo "OK: esquema identico a Rails $sha"
