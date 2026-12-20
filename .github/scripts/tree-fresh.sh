#!/usr/bin/env bash
# tree-fresh.sh <decide|publish|sweep> · D-06 plan B (sin cola de merge): «rama al dia SOLO cuando el arbol difiere».
# Idea: D-05 omite la suite en el push a la base si el arbol del merge ya se probo en el PR (estado `tested-tree`, ver ci-tree-status.sh). Si la base
# se movio y el arbol del merge de HOY difiere del probado, hay que probarlo de nuevo: en vez de exigir «rama al dia» siempre (strict, que obliga a
# actualizar TODA rama tras cada merge), el estado `tree-fresh` se pone en ROJO solo en ese caso y pide actualizar la rama (un push, un CI) antes de fusionar.
#  decide   HEAD_REF MERGEABLE(true|false|null) TESTED_TREE CURRENT_TREE [DRAFT]  -> state=success|failure|pending, message=, action=none|update-branch|resolve-conflict|wait|run-ci
#  publish  REPO PR                       -> lee el PR (mergeable, merge_commit_sha, head, base) y el `tested-tree` del head, y publica el estado `tree-fresh` en el head
#  sweep    REPO BASE                     -> publish de todos los PR abiertos contra BASE (se llama en cada push a la base: la base se movio)
# El estado se publica por la API de statuses (contexto `tree-fresh`); un ruleset puede exigir ese contexto (ver grouped/tree-fresh JSON, DESACTIVADO).
# NB-4 (revision final, L-1936): UNIVERSAL. Aplica a TODA PR gateada (la misma definicion que ci-plan.sh: toda PR salvo Dependabot y las de ramas de INTEGRACION main / develop / develop-… / develop/…
# del MISMO repo; datos de repo ausentes => gateada, falla cerrado) y no solo a agent/*: todas las PR gateadas publican `tested-tree` (ci.yml) y este estado compara contra el. D-03 (`grouped-only`) y D-04 (cuota)
# siguen siendo solo agent/* por diseño. Integracion, Dependabot y borradores: success «no aplica» (el estado debe existir siempre para no dejar el contexto requerido en «Expected»).
# T-05 × TREE_SKIP: `tested-tree` puede venir marcado `partial:<arbol>` (el run de PR pudo saltar las 2 specs lentas, ver ci-tree-status.sh); aqui solo importa la IGUALDAD de arbol, asi que se quita el prefijo.
# LIMITES CONOCIDOS (D-06, triados en la correccion): (1) el arbol del merge difiere siempre que la base cambie CUALQUIER archivo, asi que tras casi cada merge
#   a la base el estado pasa a rojo: el ahorro frente a «rama al dia» estricto hay que medirlo en el sandbox antes de darlo por bueno (no es un falso verde).
#   (2) `pending` (mergeable sigue null tras TREE_FRESH_TRIES x TREE_FRESH_SLEEP) bloquea y se reevalua solo en el siguiente evento (push al PR, push a la base o
#   workflow_dispatch): no hay reintento propio; es falla cerrada, no falso verde. Activacion: vigilar PR atascados en pending en el sandbox.
# F2 (sandbox 19-dic): tras mover la base, `merge_commit_sha` puede quedar DESACTUALIZADO >10 min (el merge de prueba se recalcula de forma perezosa) y su
#   arbol seria el del merge con la base VIEJA: comparar contra el probado daba `success` falso. Ahora un `success` por «arbol igual» exige que el PRIMER padre
#   del merge-commit sea el TIP ACTUAL de la base (consulta viva, repos/R/branches/BASE) y que el merge tenga EXACTAMENTE 2 padres [base, head] (1 padre o >=3 no es el merge de prueba: pending); el segundo debe ser el head del PR. Justo antes del POST se relee el tip (carrera con el sweep del push). Si no coincide
#   (o no se puede leer: null, 404, error de red) => `pending` (action=wait), NUNCA success; se reintenta TREE_FRESH_TRIES x TREE_FRESH_SLEEP y se reevalua en el
#   siguiente evento. Un `failure` por «arbol distinto» tambien exige la frescura (un merge viejo no puede pedir actualizar la rama por el motivo equivocado).
# Idéntico en api/os/front: se edita en devx/tools/ci/ y se copia (prueba de hash).
set -euo pipefail
# ¿PR gateada? (misma regla que ci-plan.sh) is_gated HEAD_REF PR_USER HEAD_REPO BASE_REPO. Los nombres de rama distinguen mayusculas (`Main` no es integracion); los repos no (como GitHub).
lc() { printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]'; }
is_gated() {
  [ "${2:-}" != 'dependabot[bot]' ] || return 1
  if [ -n "${3:-}" ] && [ -n "${4:-}" ] && [ "$(lc "$3")" = "$(lc "$4")" ]; then
    case "${1:-}" in main | develop | develop-* | develop/*) return 1 ;; esac
  fi
  return 0
}

decide() {
  local out=${GITHUB_OUTPUT:-/dev/stdout}
  o() { printf 'state=%s\nmessage=%s\naction=%s\n' "$1" "$2" "$3" >>"$out"; }
  is_gated "${HEAD_REF:-}" "${PR_USER:-}" "${HEAD_REPO:-}" "${BASE_REPO:-}" || { o success "no aplica: PR de integracion (main/develop) o Dependabot" none; return; }
  TESTED_TREE=$(printf '%s' "${TESTED_TREE:-}" | tr -d '[:space:]'); TESTED_TREE=${TESTED_TREE#partial:}; CURRENT_TREE=$(printf '%s' "${CURRENT_TREE:-}" | tr -d '[:space:]')
  [ "${DRAFT:-}" != true ] || { o success "borrador: no aplica" none; return; }
  # MERGE_FRESH (lo calcula publish): true = el primer padre del merge es el tip vivo de la base; stale = no lo es; cualquier otra cosa (vacio, unknown) = no se pudo verificar.
  case "${MERGEABLE:-}" in
    false) o failure "conflicto con la base: resuelve el conflicto (un push) y se vuelve a calcular" resolve-conflict; return ;;
    true) ;;
    *) o pending "GitHub aun calcula si el PR se puede fusionar" wait; return ;;
  esac
  if [ -z "${TESTED_TREE:-}" ]; then o success "sin tested-tree: no hay arbol que comparar; el CI del head (ci-gate) decide" run-ci; return; fi
  if [ -z "${CURRENT_TREE:-}" ]; then o pending "sin merge_commit_sha todavia" wait; return; fi
  case "${MERGE_FRESH:-}" in
    true) ;;
    stale) o pending "merge_commit_sha desactualizado (su base no es el tip actual): GitHub lo recalcula; se reevalua en el siguiente evento" wait; return ;;
    *) o pending "no pude verificar que el merge_commit_sha sea de la base actual: pendiente, nunca success" wait; return ;;
  esac
  if [ "$TESTED_TREE" = "$CURRENT_TREE" ]; then o success "arbol del merge = arbol probado: no hace falta actualizar la rama" none
  else o failure "la base cambio y el arbol del merge difiere del probado: actualiza la rama (merge de la base) para probar el arbol real" update-branch; fi
}

# PR -> variables de decide (lee de la API; sin checkout)
pr_inputs() { # REPO PR
  local j; j=$(gh api "repos/$1/pulls/$2" --jq '{head_ref:.head.ref, head_sha:.head.sha, base_ref:.base.ref, draft, mergeable, merge: .merge_commit_sha, user: (.user.login // ""), head_repo: (.head.repo.full_name // ""), base_repo: (.base.repo.full_name // "")}')
  HEAD_REF=$(jq -r .head_ref <<<"$j"); PR_USER=$(jq -r .user <<<"$j"); HEAD_REPO=$(jq -r .head_repo <<<"$j"); BASE_REPO=$(jq -r .base_repo <<<"$j"); HEAD_SHA=$(jq -r .head_sha <<<"$j"); BASE_REF=$(jq -r '.base_ref // ""' <<<"$j"); DRAFT=$(jq -r .draft <<<"$j"); MERGEABLE=$(jq -r '.mergeable | tostring' <<<"$j" 2>/dev/null || true); MERGE_SHA=$(jq -r '.merge // ""' <<<"$j")
}
# TESTED_TREE / CURRENT_TREE / MERGE_FRESH de un PR ya leido (humanos y borradores: decide dice «no aplica»; se ahorran las llamadas).
# Las consultas de frescura nunca abortan el script: un fallo (404, red, null) deja MERGE_FRESH=unknown => decide publica pending.
gather() { # REPO
  local repo=$1 m tip np p0 p1
  TESTED_TREE=""; CURRENT_TREE=""; MERGE_FRESH=""; TIP_USED=""
  is_gated "$HEAD_REF" "$PR_USER" "$HEAD_REPO" "$BASE_REPO" && [ "$DRAFT" != true ] || return 0
  TESTED_TREE=$(gh api "repos/$repo/commits/$HEAD_SHA/statuses?per_page=100" --jq '[.[] | select(.context == "tested-tree" and .state == "success") | .description] | first // ""') || TESTED_TREE=""
  [ -n "$MERGE_SHA" ] || return 0
  if m=$(gh api "repos/$repo/git/commits/$MERGE_SHA" --jq '[.tree.sha // "", (.parents | length | tostring), (.parents[0].sha // ""), (.parents[1].sha // "")] | join("|")' 2>/dev/null); then
    IFS='|' read -r CURRENT_TREE np p0 p1 <<<"$m"   # separador visible: con espacios un padre vacio desplazaria los campos
  else CURRENT_TREE=""; fi
  [ -n "$CURRENT_TREE" ] && [ "$CURRENT_TREE" != null ] || { CURRENT_TREE=""; return 0; }
  MERGE_FRESH=unknown
  [ -n "$BASE_REF" ] || return 0
  tip=$(gh api "repos/$repo/branches/$BASE_REF" --jq '.commit.sha // ""' 2>/dev/null) || tip=""
  case "$tip" in "" | null) return 0 ;; esac
  case "${p0:-}" in "" | null) return 0 ;; esac
  # El merge de prueba de GitHub de un PR abierto tiene EXACTAMENTE 2 padres [base, head]; 1 padre (forma squash) o >=3 (octopus) no es esa forma: no se da por fresco.
  [ "${np:-0}" = 2 ] || return 0
  if [ "$p0" != "$tip" ]; then MERGE_FRESH=stale
  elif [ "${p1:-}" != "$HEAD_SHA" ]; then MERGE_FRESH=stale   # test-merge de otro head (el PR se actualizo y el merge no se recalculo)
  else MERGE_FRESH=true; TIP_USED=$tip; fi
}
publish() { # REPO PR
  local repo=$1 pr=$2 tries=${TREE_FRESH_TRIES:-5} d i
  TESTED_TREE=""; CURRENT_TREE=""; MERGE_FRESH=""
  for i in $(seq 1 "$tries"); do
    pr_inputs "$repo" "$pr"
    if [ "$MERGEABLE" != null ]; then gather "$repo"; [ "$MERGE_FRESH" != stale ] && break; fi
    [ "$i" -lt "$tries" ] && sleep "${TREE_FRESH_SLEEP:-6}"
  done
  # sin head valido no hay a que SHA publicar (pulls devolvio null/{}/vacio): no se hace POST a statuses/null; falla ruidosa (en sweep el pending previo queda)
  case "${HEAD_SHA:-}" in "" | null) echo "::error::PR #$pr: la API no devolvio head.sha; no se publica nada" >&2; return 1 ;; esac
  export HEAD_REF PR_USER HEAD_REPO BASE_REPO DRAFT MERGEABLE TESTED_TREE CURRENT_TREE MERGE_FRESH
  d=$(GITHUB_OUTPUT=/dev/stdout decide); local st msg act tip2
  st=$(sed -n 's/^state=//p' <<<"$d"); msg=$(sed -n 's/^message=//p' <<<"$d"); act=$(sed -n 's/^action=//p' <<<"$d")
  # Carrera (revision NB-3): la base pudo moverse entre leer su tip y publicar (el sweep del push ya habria puesto pending y este success lo taparia). Se relee el tip
  # JUSTO antes del POST: un success por «arbol igual» solo sale si sigue siendo el mismo; si cambio o no se puede leer => pending. Ventana residual: ms entre esta lectura y el POST.
  if [ "$st" = success ] && [ "$act" = none ] && [ "${MERGE_FRESH:-}" = true ]; then
    tip2=$(gh api "repos/$repo/branches/$BASE_REF" --jq '.commit.sha // ""' 2>/dev/null) || tip2=""
    if [ -z "$tip2" ] || [ "$tip2" != "${TIP_USED:-}" ]; then st="pending"; act="wait"; msg="la base se movio mientras se evaluaba: se reevalua en el siguiente evento"; fi
  fi
  # NB-7: un POST final fallido (403/5xx) NO se silencia: antes el `||` de sweep desactivaba `set -e` y se imprimia «tree-fresh=success» sin haberlo publicado. Ahora log honesto y rc 1
  # (el job termina en rojo; el estado previo —pending del sweep— queda: falla cerrado).
  if ! gh api -X POST "repos/$repo/statuses/$HEAD_SHA" -f state="$st" -f context=tree-fresh -f "description=${msg:0:140}" >/dev/null; then
    echo "::error::PR #$pr $HEAD_SHA: NO se pudo publicar tree-fresh=$st (403/5xx de la API de statuses); el estado anterior se mantiene (pending bloquea)" >&2; return 1
  fi
  echo "PR #$pr $HEAD_SHA tree-fresh=$st action=$act"
}
sweep() { # REPO BASE
  local repo=$1 base=$2 rows n ref sha draft usr hrepo brepo
  rows=$(gh api --paginate "repos/$repo/pulls?state=open&base=$base&per_page=100" --jq '.[] | [.number, .head.ref, .head.sha, .draft, (.user.login // ""), (.head.repo.full_name // ""), (.base.repo.full_name // "")] | map(tostring) | join("\u001f")')   # separador \x1f: un campo vacio (fork borrado) no desplaza los demas (el tab es espacio en blanco de IFS y los colapsa)
  # 1) la base se movio: cualquier estado anterior ya no vale. Antes de evaluar nada (cada PR puede tardar hasta ~30 s esperando `mergeable`) todo agent/* no
  #    borrador pasa a pending: asi un sweep cortado por tiempo deja pending (bloquea, falla cerrado) y no un success viejo (falso verde de base desplazada).
  local bad=0
  while IFS=$'\x1f' read -r n ref sha draft usr hrepo brepo; do
    [ -n "$n" ] || continue
    if is_gated "$ref" "$usr" "$hrepo" "$brepo" && [ "$draft" != true ]; then
      gh api -X POST "repos/$repo/statuses/$sha" -f state=pending -f context=tree-fresh -f "description=la base cambio: recalculando el arbol del merge" >/dev/null || { echo "::error::PR #$n: no pude poner pending (tree-fresh)" >&2; bad=1; }
    fi
  done <<<"$rows"
  # 2) evaluacion real de cada PR
  # un PR ilegible no detiene a los demas (su pending previo queda: falla cerrado); el job termina en rojo si alguno fallo
  while IFS=$'\x1f' read -r n ref sha draft usr hrepo brepo; do [ -z "$n" ] || publish "$repo" "$n" || bad=1; done <<<"$rows"
  return $bad
}

case "${1:-}" in
  decide) decide ;;
  publish) publish "${2:?REPO}" "${3:?PR}" ;;
  sweep) sweep "${2:?REPO}" "${3:?BASE}" ;;
  *) echo "uso: $0 decide|publish REPO PR|sweep REPO BASE" >&2; exit 2 ;;
esac
