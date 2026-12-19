#!/usr/bin/env bash
# D-16: prueba de nightly-should-run.sh contra REPOS REALES (solo lectura: rev-parse, rev-list, cat-file, merge-base) y un `gh` de doble.
# Uso: nightly-should-run.test.sh <repo_git:rama>...   p. ej. /Users/andres/standar/repos/standar-api:develop  (por defecto los tres).
# Con cada repo: head = origin/<rama>; verifica los 7 motivos usando commits reales de su historial. EXIT 0 = todo verde.
set -uo pipefail
S=$(cd "$(dirname "$0")" && pwd)/nightly-should-run.sh
R=/Users/andres/standar/repos
specs=("$@"); [ ${#specs[@]} -gt 0 ] || specs=("$R/standar-api:develop" "$R/standar-ai-os:develop" "$R/standar-insurance-app:main")
FAIL=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; FAIL=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; mkdir "$T/bin"
run() { local dir=$1 br=$2; shift 2; (cd "$dir" && env -i PATH="$T/bin:$PATH" HOME="$HOME" BRANCH="$br" GITHUB_OUTPUT="$T/o" "$@" bash "$S" 2>/dev/null; true); }
get() { sed -n "s/^$1=//p" "$T/o" | tail -1; }
for spec in "${specs[@]}"; do
  dir=${spec%%:*}; br=${spec##*:}; n=$(basename "$dir")
  head=$(git -C "$dir" rev-parse --verify -q "origin/$br^{commit}") || { ko "$n: no existe origin/$br"; continue; }
  p5=$(git -C "$dir" rev-parse "origin/$br~5"); p1=$(git -C "$dir" rev-parse "origin/$br~1")
  # esperado por otro camino (git log): ~N sigue el primer padre, pero p..head cuenta también lo que entra por los merges
  c1=$(git -C "$dir" log --oneline "$p1..$head" | wc -l | tr -d " "); c5=$(git -C "$dir" log --oneline "$p5..$head" | wc -l | tr -d " "); c41=$(git -C "$dir" log --oneline "$p5..$p1" | wc -l | tr -d " ")
  : >"$T/o"; run "$dir" "$br" LAST_GREEN_SHA=; [ "$(get run)/$(get reason)" = true/no-green-yet ] && ok "$n: sin verde previo -> corre (no-green-yet)" || ko "$n no-green-yet"
  : >"$T/o"; run "$dir" "$br" LAST_GREEN_SHA="$head"; [ "$(get run)/$(get reason)/$(get commits)" = false/no-commits/0 ] && ok "$n: último verde == head -> se omite (no-commits)" || ko "$n no-commits"
  : >"$T/o"; run "$dir" "$br" LAST_GREEN_SHA="$p1"; [ "$(get run)/$(get reason)/$(get commits)" = true/commits/$c1 ] && ok "$n: commits nuevos tras ~1 -> corre (commits=$c1)" || ko "$n commits=$c1 ($(get reason)/$(get commits))"
  : >"$T/o"; run "$dir" "$br" LAST_GREEN_SHA="$p5"; [ "$(get run)/$(get reason)/$(get commits)" = true/commits/$c5 ] && ok "$n: commits nuevos tras ~5 -> corre (commits=$c5)" || ko "$n commits=$c5 ($(get reason)/$(get commits))"
  : >"$T/o"; run "$dir" "$br" LAST_GREEN_SHA=zzzz; [ "$(get run)/$(get reason)" = true/bad-last ] && ok "$n: basura en vez de SHA -> corre (bad-last)" || ko "$n bad-last"
  : >"$T/o"; run "$dir" "$br" LAST_GREEN_SHA=0123456789012345678901234567890123456789; [ "$(get run)/$(get reason)" = true/unknown-base ] && ok "$n: SHA que no está en el historial -> corre (unknown-base)" || ko "$n unknown-base"
  : >"$T/o"; run "$dir" "$br" LAST_GREEN_SHA="$head" FORCE=true; [ "$(get run)/$(get reason)" = true/force ] && ok "$n: force corre aunque no haya commits" || ko "$n force"
  # divergido: un commit real de OTRA rama que no es ancestro de head (la rama de fase 1 de CI, o cualquier otra remota)
  other=$(git -C "$dir" for-each-ref --format='%(objectname)' refs/remotes/origin | while read -r s; do git -C "$dir" merge-base --is-ancestor "$s" "$head" 2>/dev/null || { echo "$s"; break; }; done)
  if [ -n "$other" ]; then : >"$T/o"; run "$dir" "$br" LAST_GREEN_SHA="$other"; [ "$(get run)/$(get reason)" = true/diverged ] && ok "$n: último verde fuera del linaje (force-push) -> corre (diverged)" || ko "$n diverged ($(get reason))"; else echo "skip - $n: sin rama divergente para probar diverged"; fi
  # HEAD_SHA explícito
  : >"$T/o"; run "$dir" "$br" HEAD_SHA="$p1" LAST_GREEN_SHA="$p5"; [ "$(get commits)" = "$c41" ] && ok "$n: HEAD_SHA explícito ($c41 commits entre ~5 y ~1)" || ko "$n HEAD_SHA explícito"
  # estado del repo intacto (solo lectura)
  [ -z "$(git -C "$dir" status --porcelain --untracked-files=no 2>/dev/null | head -1)" ] || echo "aviso - $n: el checkout principal tenía cambios previos (no son de la prueba)"
done
# consulta a GitHub con gh falso: artifact y runs, y fallos de red => corre
cat > "$T/bin/gh" <<'G'
#!/usr/bin/env bash
case "$*" in
  *"run list"*"-e workflow_dispatch"*) [ -n "${FAKE_DISPATCH_SHA:-}" ] && echo "$FAKE_DISPATCH_SHA" ;;
  *"run list"*"-e schedule"*) [ -n "${FAKE_SCHEDULE_SHA:-}" ] && echo "$FAKE_SCHEDULE_SHA" ;;
  *"run list"*) [ "${FAKE_FAIL:-}" = 1 ] && exit 1; echo 4242 ;;
  *"run download"*) [ "${FAKE_FAIL:-}" = 1 ] && exit 1; d=""; while [ $# -gt 0 ]; do [ "$1" = -D ] && d=$2; shift; done; echo "${FAKE_ARTIFACT_SHA:-}" > "$d/sha" ;;
esac
G
chmod +x "$T/bin/gh"
spec=${specs[0]}; dir=${spec%%:*}; br=${spec##*:}; head=$(git -C "$dir" rev-parse "origin/$br"); p1=$(git -C "$dir" rev-parse "origin/$br~1")
gh_run() { : >"$T/o"; (cd "$dir" && env -i PATH="$T/bin:$PATH" HOME="$HOME" BRANCH="$br" GITHUB_OUTPUT="$T/o" REPO=o/r GH_TOKEN=x WORKFLOW=w.yml "$@" bash "$S" 2>/dev/null; true); }
gh_run LAST_GREEN_MODE=artifact FAKE_ARTIFACT_SHA="$p1"; [ "$(get reason)/$(get last_green)" = "commits/$p1" ] && ok "modo artifact: lee el SHA del artefacto del último run verde" || ko "modo artifact"
gh_run LAST_GREEN_MODE=artifact FAKE_FAIL=1; [ "$(get reason)" = no-green-yet ] && ok "modo artifact: fallo de gh => corre (no-green-yet)" || ko "artifact con fallo de gh"
gh_run LAST_GREEN_MODE=runs FAKE_SCHEDULE_SHA="$head"; [ "$(get reason)" = no-commits ] && ok "modo runs: head_sha del último run verde (schedule) == head -> se omite" || ko "modo runs schedule"
gh_run LAST_GREEN_MODE=runs FAKE_DISPATCH_SHA="$p1" FAKE_SCHEDULE_SHA="$head"; [ "$(get last_green)" = "$p1" ] && ok "modo runs: prefiere workflow_dispatch si existe (orden de EVENTS)" || ko "modo runs orden"
gh_run LAST_GREEN_MODE=runs EVENTS=schedule FAKE_DISPATCH_SHA="$p1" FAKE_SCHEDULE_SHA="$head"; [ "$(get last_green)" = "$head" ] && ok "modo runs: EVENTS=schedule ignora los dispatch" || ko "modo runs EVENTS"
exit $FAIL
