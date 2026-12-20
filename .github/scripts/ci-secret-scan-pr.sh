#!/usr/bin/env bash
# H03 · gitleaks en el CI de PR: escanea SOLO los commits que trae el PR (HEAD^1..HEAD^2 del merge commit de `pull_request`).
# Misma versión (8.30.1, binario con SHA-256 fijado: ci-install-gitleaks.sh) y misma config (.gitleaks.toml = devx/gates/gitleaks-default.toml) que `standar gate` (secrets-diff.sh).
# El historial completo (con .gitleaks-baseline.json) lo audita el nocturno (ci-audit-nightly.yml). Informe redactado: nunca imprime valores.
# Uso: ci-secret-scan-pr.sh [directorio-del-binario]   (GITLEAKS_BIN=ruta fuerza un binario ya instalado).  rc 0 limpio/omitido · 1 secretos · 2 entorno.
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd)
bin=${GITLEAKS_BIN:-}
if [ -z "$bin" ]; then
  d=${1:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/gitleaks-bin}
  bash "$SD/ci-install-gitleaks.sh" "$d" >/dev/null || { echo "::error::no se pudo instalar gitleaks (sha256 o descarga)" >&2; exit 2; }
  bin=$d/gitleaks
fi
# El job lint hace un checkout superficial (idéntico a main, sin fetch-depth): en un evento pull_request se baja aquí el historial que falte, solo cuando el escaneo corre.
if [ "${GITHUB_EVENT_NAME:-}" = pull_request ] && [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
  git fetch --quiet --no-tags --unshallow origin >/dev/null 2>&1 || { echo "::error::no se pudo completar el historial del checkout (git fetch --unshallow)" >&2; exit 2; }
fi
if ! git rev-parse -q --verify HEAD^2 >/dev/null 2>&1; then
  # En un evento pull_request el checkout SIEMPRE es un merge con dos padres: si no se ven, el checkout es superficial y omitir el escaneo sería un falso verde.
  [ "${GITHUB_EVENT_NAME:-}" = pull_request ] && { echo "::error::evento pull_request sin los padres del merge aun tras completar el historial: no se puede escanear" >&2; exit 2; }
  echo "::notice::HEAD no es un merge de PR: nada que escanear aquí (el historial completo lo audita el nocturno)"; exit 0
fi
base=$(git rev-parse HEAD^1); head=$(git rev-parse HEAD^2)
git cat-file -e "$base^{commit}" 2>/dev/null && git cat-file -e "$head^{commit}" 2>/dev/null || { echo "::error::faltan commits del PR (¿checkout superficial? usa fetch-depth: 0)" >&2; exit 2; }
cfg=()
[ -f .gitleaks.toml ] && cfg=(--config .gitleaks.toml)
ign=()
[ -f .gitleaksignore ] && ign=(--gitleaks-ignore-path .gitleaksignore)
rep=$(mktemp "${TMPDIR:-/tmp}/gitleaks-pr.XXXXXX")
"$bin" git --redact --no-banner --exit-code 1 ${cfg[@]+"${cfg[@]}"} ${ign[@]+"${ign[@]}"} --log-opts="$base..$head" --report-format json --report-path "$rep" . >/dev/null 2>&1
rc=$?
if [ "$rc" = 1 ]; then
  [ -s "$rep" ] || { echo "::error::gitleaks salió con rc 1 sin informe válido (config rota): no hay veredicto" >&2; rm -f "$rep"; exit 2; }
  echo "::error::gitleaks halló secretos en los commits del PR (valores redactados):" >&2
  python3 -I -c 'import json,sys; [print("  %s %s:%s (commit %s)" % (f["RuleID"], f["File"], f["StartLine"], f["Commit"][:10])) for f in json.load(open(sys.argv[1]))]' "$rep" >&2
  rm -f "$rep"; exit 1
fi
rm -f "$rep"
[ "$rc" = 0 ] || { echo "::error::gitleaks falló (rc $rc)" >&2; exit 2; }
echo "gitleaks: sin secretos en $base..$head"
