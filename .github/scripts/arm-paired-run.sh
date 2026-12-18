#!/usr/bin/env bash
# D-14 · arnés pareado x64/arm64 para el repo SANDBOX PÚBLICO (los minutos de repos públicos son gratis). NUNCA contra Standar-ai/*.
#   arm-paired-run.sh run <owner/repo> <workflow.yml> <ref> <K> [--out DIR] [--dry-run]
#       Lanza, por repetición, una corrida x64 y una arm64 del workflow (workflow_dispatch con -f runner_arch=x64|arm64; el orden se
#       alterna por repetición para repartir el ruido), espera a que terminen y llama a collect + arm-paired-report.py.
#   arm-paired-run.sh collect <owner/repo> <salida.json> <run_id:arch:rep>...
#       Construye runs.json (jobs, duraciones, etiquetas de runner, SHA) de corridas ya hechas; sin lanzar nada.
# Salvaguardas: se niega si el repo es privado (gastaría cuota), si es de la organización Standar-ai, o si K < 1. Requiere gh y jq.
# Variables: ARM_POLL_S (60) sondeo; ARM_WAIT_MAX_S (21600) espera máxima; ARM_DISPATCH_WAIT_S (90) para ver la corrida nueva.
set -euo pipefail
die() { echo "arm-paired-run: $*" >&2; exit 2; }
guard_repo() {
  case "$1" in */*) ;; *) die "usa owner/repo";; esac
  case "$1" in Standar-ai/*|standar-ai/*) die "NUNCA contra repos reales de Standar-ai ($1): solo el sandbox público";; esac
  [ "$(gh repo view "$1" --json isPrivate -q .isPrivate)" = false ] || die "$1 es privado o no accesible: el arnés solo corre en repos públicos (minutos gratis)"
}
collect() {
  local repo=$1 out=$2; shift 2; local tmp; tmp=$(mktemp); echo '[]' > "$tmp"
  local spec id arch rep
  for spec in "$@"; do
    IFS=: read -r id arch rep <<<"$spec"
    [ "$arch" = x64 ] || [ "$arch" = arm64 ] || die "arquitectura inválida en $spec"
    local sha jobs
    sha=$(gh api "repos/$repo/actions/runs/$id" --jq .head_sha)
    jobs=$(gh api --paginate "repos/$repo/actions/runs/$id/jobs?per_page=100&filter=latest" --jq '.jobs[] | {name, conclusion, started_at, completed_at, labels}' | jq -s .)
    jq --arg id "$id" --arg arch "$arch" --argjson rep "$rep" --arg sha "$sha" --argjson jobs "$jobs" \
       '. + [{run_id: ($id|tonumber), arch: $arch, rep: $rep, head_sha: $sha, jobs: $jobs}]' "$tmp" > "$tmp.n" && mv "$tmp.n" "$tmp"
  done
  mv "$tmp" "$out"; echo "runs.json: $out ($# corridas)"
}
run() {
  local repo=$1 wf=$2 ref=$3 k=$4; shift 4; local out=. dry=0
  while [ $# -gt 0 ]; do case "$1" in --out) out=$2; shift 2;; --dry-run) dry=1; shift;; *) die "argumento desconocido: $1";; esac; done
  [[ "$k" =~ ^[0-9]+$ ]] && [ "$k" -ge 1 ] || die "K debe ser un entero >= 1"
  guard_repo "$repo"
  mkdir -p "$out"; local specs=() rep arch order
  for rep in $(seq 1 "$k"); do
    if [ $((rep % 2)) = 1 ]; then order="x64 arm64"; else order="arm64 x64"; fi
    for arch in $order; do
      echo "+ gh workflow run $wf -R $repo --ref $ref -f runner_arch=$arch   (rep $rep)"
      [ "$dry" = 1 ] && continue
      local before id=""; before=$(gh run list -R "$repo" -w "$wf" -e workflow_dispatch -L 30 --json databaseId -q '.[].databaseId' | sort -n | tail -1)
      gh workflow run "$wf" -R "$repo" --ref "$ref" -f "runner_arch=$arch" >/dev/null
      local t=0
      while [ -z "$id" ] && [ "$t" -lt "${ARM_DISPATCH_WAIT_S:-90}" ]; do
        sleep 3; t=$((t + 3))
        id=$(gh run list -R "$repo" -w "$wf" -e workflow_dispatch -L 30 --json databaseId -q ".[].databaseId | select(. > ${before:-0})" | sort -n | head -1)
      done
      [ -n "$id" ] || die "no apareció la corrida de $arch rep $rep"
      specs+=("$id:$arch:$rep")
    done
  done
  [ "$dry" = 1 ] && { echo "(dry-run: nada lanzado)"; return 0; }
  local waited=0 pending
  while :; do
    pending=0; local s
    for s in "${specs[@]}"; do [ "$(gh run view "${s%%:*}" -R "$repo" --json status -q .status)" = completed ] || pending=$((pending + 1)); done
    [ "$pending" = 0 ] && break
    [ "$waited" -lt "${ARM_WAIT_MAX_S:-21600}" ] || die "tiempo agotado con $pending corridas sin terminar: ${specs[*]}"
    echo "esperando $pending corridas..."; sleep "${ARM_POLL_S:-60}"; waited=$((waited + ${ARM_POLL_S:-60}))
  done
  collect "$repo" "$out/runs.json" "${specs[@]}"
  python3 "$(dirname "$0")/arm-paired-report.py" --runs "$out/runs.json" --json "$out/report.json" | tee "$out/report.md"
}
cmd=${1:-}; shift || true
case "$cmd" in
  run) [ $# -ge 4 ] || die "uso: run <owner/repo> <workflow.yml> <ref> <K> [--out DIR] [--dry-run]"; run "$@" ;;
  collect) [ $# -ge 3 ] || die "uso: collect <owner/repo> <salida.json> <run_id:arch:rep>..."; guard_repo "$1"; collect "$@" ;;
  *) sed -n 2,11p "$0"; exit 2 ;;
esac
