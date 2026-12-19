#!/usr/bin/env bash
# D-08: pruebas de ci-docs-only.sh (decide si TODO el diff del PR es solo documentacion segura) y guarda de la lista de rutas.
# Uso: bash .github/scripts/ci-docs-only.test.sh  (desde cualquier carpeta del repo)
set -uo pipefail
SD=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$SD/../.." && pwd); cd "$ROOT" || exit 2
PASS=0; FAIL=0
eq() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: esperado='$2' real='$3'"; fi; }
P=.github/ci-docs-only-paths.txt
d() { printf '%s\n' "$@" | PATHS_FILE=$P bash "$SD/ci-docs-only.sh" | sed "s/^docs_only=//"; }
eq "solo runbook"                    true  "$(d docs/runbooks/x.md)"
eq "varios permitidos"               true  "$(d docs/runbooks/a.md docs/ops/b.md PLAN_RECORDS.md .bruno/x/y.bru docs/sta-1-x.md)"
eq "un codigo mezclado"              false "$(d docs/runbooks/a.md app/models/user.rb)"
eq "README.md NO es seguro"          false "$(d README.md)"
eq "AGENTS.md NO es seguro"          false "$(d AGENTS.md)"
eq ".claude NO es seguro"            false "$(d .claude/rules/models.md)"
eq "docs/exports.md NO es seguro"    false "$(d docs/exports.md)"
eq "swagger NO es seguro"            false "$(d swagger/v1/swagger.yaml)"
eq "workflow NO es seguro"           false "$(d .github/workflows/ci.yml)"
eq "lista vacia => false (falla cerrado)" false "$(d)"
eq "linea vacia sola => false"       false "$(printf '\n' | PATHS_FILE=$P bash "$SD/ci-docs-only.sh" | sed "s/^docs_only=//")"
eq "traversal no cuela"              false "$(d docs/runbooks/../../app/x.rb)"
eq "bruno README no (nombre generico)" false "$(d .bruno/README.md)"
eq "mayusculas distintas no cuelan"  false "$(d DOCS/runbooks/a.md)"
eq "archivo de patrones ausente => false" false "$(printf 'docs/ops/a.md\n' | PATHS_FILE=/nonexistent bash "$SD/ci-docs-only.sh" | sed "s/^docs_only=//")"
eq "patron comentado no cuenta"      false "$(d '#')"
# Guarda: ningun archivo del repo que los tests/app puedan leer esta en la lista (heuristica: linea con una API de lectura y el nombre del archivo)
tracked=$(git ls-files | while IFS= read -r f; do r=$(printf '%s\n' "$f" | PATHS_FILE=$P bash "$SD/ci-docs-only.sh"); [ "$r" = docs_only=true ] && echo "$f"; done)
[ -n "$tracked" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "FAIL guarda: la lista no cubre ningun archivo"; }
leaks=0
while IFS= read -r f; do
  [ -n "$f" ] || continue; b=$(basename "$f")
  for needle in "$f" "$b"; do
    hit=$(grep -rnF -- "$needle" spec app lib config bin db ecs Rakefile Dockerfile compose.yaml .rubocop.yml .github/workflows 2>/dev/null | grep -v '^spec/fixtures' | grep -E '(Rails\.root|File\.|Pathname|\.read|glob|join\(|readlines|exist)' | head -2)
    [ -z "$hit" ] || { leaks=$((leaks+1)); echo "FAIL guarda: $f lo lee: $hit"; }
  done
done <<<"$tracked"
eq "guarda: ningun archivo de la lista es leido por tests/app" 0 "$leaks"
# --- ci-docs-only-pr.sh con un `gh` de doble ---
FB=$(mktemp -d); trap 'rm -rf "$FB"' EXIT
cat > "$FB/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  *--paginate*) [ -n "${FAKE_FAIL_FILES:-}" ] && exit 1; cat "$FAKE_ROWS" ;;
  *) [ -n "${FAKE_FAIL_COUNT:-}" ] && exit 1; echo "$FAKE_COUNT" ;;
esac
GH
chmod +x "$FB/gh"
pr() { env -i PATH="$FB:$PATH" REPO=o/r PR=1 PATHS_FILE="$ROOT/$P" "$@" bash "$SD/ci-docs-only-pr.sh"; }
printf 'docs/ops/a.md\t\ndocs/runbooks/b.md\t\n' > "$FB/rows"
eq "pr: dos archivos permitidos" docs_only=true "$(pr FAKE_ROWS="$FB/rows" FAKE_COUNT=2)"
eq "pr: conteo no coincide (truncado) => false" docs_only=false "$(pr FAKE_ROWS="$FB/rows" FAKE_COUNT=3)"
eq "pr: 3000 archivos => false" docs_only=false "$(pr FAKE_ROWS="$FB/rows" FAKE_COUNT=3000)"
eq "pr: 0 archivos => false" docs_only=false "$(pr FAKE_ROWS="$FB/rows" FAKE_COUNT=0)"
eq "pr: error de la API (conteo) => false" docs_only=false "$(pr FAKE_ROWS="$FB/rows" FAKE_COUNT=2 FAKE_FAIL_COUNT=1)"
eq "pr: error de la API (archivos) => false" docs_only=false "$(pr FAKE_ROWS="$FB/rows" FAKE_COUNT=2 FAKE_FAIL_FILES=1)"
printf 'docs/ops/a.md\t\ndocs/ops/new.md\tapp/models/user.rb\n' > "$FB/rows2"
eq "pr: renombre desde codigo => false (previous_filename cuenta)" docs_only=false "$(pr FAKE_ROWS="$FB/rows2" FAKE_COUNT=2)"
printf 'docs/ops/a.md\t\napp/x.rb\t\n' > "$FB/rows3"
eq "pr: un archivo de codigo => false" docs_only=false "$(pr FAKE_ROWS="$FB/rows3" FAKE_COUNT=2)"
eq "pr: sin REPO => false" docs_only=false "$(env -i PATH="$FB:$PATH" PR=1 bash "$SD/ci-docs-only-pr.sh")"
echo "-- $PASS ok, $FAIL fallos"; [ "$FAIL" -eq 0 ]
