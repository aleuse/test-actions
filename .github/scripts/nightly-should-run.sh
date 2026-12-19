#!/usr/bin/env bash
# D-16 · ¿hubo commits en la rama de integración desde el último nocturno verde? Solo lee (git + gh de lectura); nunca escribe.
# Entradas (env):
#   BRANCH        rama de integración (develop en api/os, main en front). Se lee origin/$BRANCH (checkout con fetch-depth: 0).
#   HEAD_SHA      (opcional) SHA a probar; por defecto git rev-parse origin/$BRANCH.
#   LAST_GREEN_SHA (opcional; si está definida, aunque vacía, no se consulta GitHub) último SHA con el nocturno verde.
#   FORCE         'true' = correr aunque no haya commits (workflow_dispatch con force).
#   Para consultar GitHub (LAST_GREEN_SHA sin definir): REPO (owner/repo), GH_TOKEN, WORKFLOW (archivo), LAST_GREEN_MODE:
#     artifact  último run `success` de WORKFLOW cuyo artefacto ARTIFACT (por defecto nightly-green) trae el SHA (api: el nocturno
#               corre desde la rama por defecto pero prueba develop, así que el SHA probado viaja en el artefacto);
#     runs      último run `success` de WORKFLOW (EVENTS, por defecto workflow_dispatch,schedule) sobre la rama BRANCH_FILTER (vacía = sin
#               filtro) y su head_sha ES el SHA probado (front: el nocturno corre en main; os: ci.yml lanzado con --ref develop).
# Salida (a $GITHUB_OUTPUT o stdout): run=true|false  reason=<motivo>  head=<sha>  last_green=<sha|vacío>  commits=<n|vacío>
# Motivos: force · no-green-yet · bad-last (no parece un SHA) · unknown-base (el SHA no está en el historial: reescritura o clon corto) ·
#          diverged (el último verde ya no es ancestro: force-push) · commits · no-commits (head == último verde: se omite).
# Ante la duda, corre: un nocturno de más cuesta minutos; uno de menos esconde un rojo. Salida 0 siempre que pueda decidir.
set -euo pipefail
BRANCH=${BRANCH:-develop}
out() { local o=${GITHUB_OUTPUT:-/dev/stdout}; printf 'run=%s\nreason=%s\nhead=%s\nlast_green=%s\ncommits=%s\n' "$1" "$2" "$head" "$last" "${3:-}" >>"$o"; echo "nightly: run=$1 reason=$2 head=${head:0:12} last_green=${last:0:12} commits=${3:-}" >&2; }
head=${HEAD_SHA:-$(git rev-parse --verify -q "origin/$BRANCH^{commit}" || true)}
last=""
if [ -z "$head" ]; then echo "::error::no existe origin/$BRANCH (¿checkout sin fetch-depth: 0?)" >&2; exit 1; fi

lookup() { # imprime el SHA o nada; cualquier fallo de red/permisos = nada (y se corre)
  case "${LAST_GREEN_MODE:-artifact}" in
    artifact)
      local id d; id=$(gh run list -R "$REPO" -w "$WORKFLOW" -s success -L 1 --json databaseId -q '.[0].databaseId // empty' 2>/dev/null || true)
      [ -n "$id" ] || return 0
      d=$(mktemp -d); gh run download "$id" -R "$REPO" -n "${ARTIFACT:-nightly-green}" -D "$d" >/dev/null 2>&1 || { rm -rf "$d"; return 0; }
      tr -d '[:space:]' <"$d/sha" 2>/dev/null || true; rm -rf "$d" ;;
    runs)
      local args=(-R "$REPO" -w "$WORKFLOW" -s success -L 1 --json headSha -q '.[0].headSha // empty'); local ev
      [ -n "${BRANCH_FILTER:-}" ] && args+=(-b "$BRANCH_FILTER")
      for ev in $(echo "${EVENTS:-workflow_dispatch,schedule}" | tr ',' ' '); do
        local s; s=$(gh run list "${args[@]}" -e "$ev" 2>/dev/null || true)
        [ -n "$s" ] && { echo "$s"; return 0; }
      done ;;
  esac
}
if [ "${LAST_GREEN_SHA+x}" = x ]; then last=$LAST_GREEN_SHA; else last=$(lookup || true); fi
last=$(printf '%s' "$last" | tr -d '[:space:]')

if [ "${FORCE:-}" = true ]; then out true force; exit 0; fi
if [ -z "$last" ]; then out true no-green-yet; exit 0; fi
if ! [[ "$last" =~ ^[0-9a-f]{40}$ ]]; then out true bad-last; exit 0; fi
if [ "$last" = "$head" ]; then out false no-commits 0; exit 0; fi
if ! git cat-file -e "${last}^{commit}" 2>/dev/null; then out true unknown-base; exit 0; fi
if git merge-base --is-ancestor "$last" "$head" 2>/dev/null; then
  n=$(git rev-list --count "$last..$head"); out true commits "$n"
else
  out true diverged
fi
