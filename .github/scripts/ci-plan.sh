#!/usr/bin/env bash
# ci-plan.sh · decide si el CI corre en este evento. Pura (solo env); salida run=/reason=/consume= a $GITHUB_OUTPUT (o stdout).
# Entradas: EVENT_NAME ACTION DRAFT HEAD_REF PR_USER LABEL LABELS(json) CI_PROFILE CI_GATING TREE_SKIP HEAD_REPO BASE_REPO (CI_GATING_HUMANS: obsoleta, sin efecto) TESTED RERUN LIVE_DRAFT LIVE_LABELS(json) CI_DOCS_ONLY DOCS_ONLY.
# FLUJO NUEVO POR DEFECTO (L-1936): con CI_PROFILE y CI_GATING/TREE_SKIP SIN definir el gating y TREE_SKIP están ENCENDIDOS. `CI_PROFILE=legacy` = rollback total (con CI_GATING sin definir => comportamiento de siempre:
# todo corre); `CI_GATING=off` apaga solo el gating; un valor raro (`on `, `yes`, CI_PROFILE=legacy␠) es un ERROR visible (rc 1, plan rojo), nunca se apaga en silencio. Ver ci-profile.sh.
# `ci.yml` NO lleva `labeled`/`ready_for_review`
# en su trigger (L-1928: un run no-op de esos eventos puede dejar mergeable un head rojo); con el gating encendido los reanuda
# `ci-trigger.yml` (D-01 diseño B2): añade/lee `ci:run` y hace `gh run rerun` del run `pull_request` del head, que sigue siendo el MISMO
# run (misma suite de checks, evento pull_request: sí cuenta para el check requerido; los checks de un `workflow_dispatch` NO cuentan, doc de
# GitHub «Troubleshooting required status checks»). Un re-run conserva el payload original, por eso con RERUN=true (run_attempt > 1) el
# workflow aporta el estado VIVO del PR (LIVE_DRAFT, LIVE_LABELS) y una PR bajo gating, lista y con ci:run viva corre y consume la etiqueta.
# Las acciones `labeled`/`ready_for_review` (y su rama `labeled` de abajo) solo llegarían si alguien las añade al trigger de ci.yml: no hacerlo.
# Idéntico en api/os/front: se edita en devx/tools/ci/ y se copia (prueba de hash).
set -euo pipefail
# Interruptores: ci-profile.sh (misma carpeta). GitHub compara `vars.X == 'on'` sin distinguir mayúsculas y SIN recortar (F1, sandbox 19-dic); ci-profile.sh decide igual y
# convierte lo raro en error. rc 2 de pc_on (configuración inválida) => este script sale con 1 (plan rojo, ci-gate rojo).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ci-profile.sh"
flag() { local rc=0; pc_on "$1" || rc=$?; case $rc in 0) return 0 ;; 1) return 1 ;; *) exit 1 ;; esac; }
GATE_LABEL=ci:run
out() { # run reason consume
  local o=${GITHUB_OUTPUT:-/dev/stdout}
  printf 'run=%s\nreason=%s\nconsume=%s\n' "$1" "$2" "$3" >>"$o"
}
ev=${EVENT_NAME:-}; ac=${ACTION:-}; labels=${LABELS:-[]}

if [ "$ev" != pull_request ]; then
  # Solo el push puede omitirse, y solo si TREE_SKIP=on y el árbol ya se probó en el PR (estado tested-tree).
  if [ "$ev" = push ] && flag tree_skip && [ "${TESTED:-}" = true ]; then out false tested-tree false; else out true always false; fi
  exit 0
fi

# D-08 (api): PR cuyo diff COMPLETO es solo documentacion segura (ci-docs-only.sh) no corre CI. Interruptor propio CI_DOCS_ONLY (ENCENDIDO por defecto en el flujo nuevo; `off` o CI_PROFILE=legacy lo apagan),
# independiente de CI_GATING; DOCS_ONLY debe ser exactamente `true` (vacio/otro valor/error del calculo => corre todo). No se usa `paths-ignore`: el job `plan` siempre
# corre, `ci-gate` da verde por diseño y los checks requeridos de los jobs omitidos cuentan como exito solo porque ESTA decision es correcta.
if flag docs_only && [ "${DOCS_ONLY:-}" = true ]; then out false docs-only false; exit 0; fi

if ! flag gating; then
  case "$ac" in labeled | ready_for_review) out false noop-off false ;; *) out true gating-off false ;; esac
  exit 0
fi

has_label=false
jq -e --arg l "$GATE_LABEL" 'index($l) != null' <<<"$labels" >/dev/null 2>&1 && has_label=true

# ¿Está esta PR bajo gating? (D-02 universal, decisión del dueño 19-dic): TODA PR salvo (a) Dependabot y (b) las de ramas de INTEGRACIÓN: cabeza `main`, `develop`, `develop-…` o `develop/…` (promociones
# develop→main, ramas develop-avance…) que viven en ESTE repo. NB-2 (revisión final): ya NO es `develop*` a secas: `developer-x`, `development/x` o `develop2` NO son integración (se gatean). No distingue agente de humano: `CI_GATING_HUMANS` está OBSOLETA y no tiene efecto (CI_GATING es el único interruptor).
# BYPASS DE FORK: el nombre de la rama de cabeza lo elige el autor, y un fork puede llamar `main`/`develop` a la suya. Por eso la exención exige HEAD_REPO == BASE_REPO
# (repositorio de la cabeza == repositorio del PR, sin distinguir mayúsculas como GitHub); sin esos datos (vacíos, fork borrado) NO hay exención (falla cerrado: se gatea).
# Los nombres de rama SÍ distinguen mayúsculas (`Main`/`Develop` no son de integración). D-03 (`grouped-only`) y D-04 (cuota) siguen siendo solo de `agent/*` y no pasan por aquí.
lc() { printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]'; }
integration=false
if [ -n "${HEAD_REPO:-}" ] && [ -n "${BASE_REPO:-}" ] && [ "$(lc "$HEAD_REPO")" = "$(lc "$BASE_REPO")" ]; then
  case "${HEAD_REF:-}" in main | develop | develop-* | develop/*) integration=true ;; esac
fi
gated=false
if [ "${PR_USER:-}" != 'dependabot[bot]' ] && ! $integration; then gated=true; fi
# Re-run pedido por ci-trigger.yml: estado vivo manda sobre el payload viejo. Solo se fuerza la CORRIDA (nunca un verde) y solo con datos vivos
# válidos (LIVE_DRAFT exactamente `false` y ci:run en LIVE_LABELS); sin dato vivo o ilegible cae a la decisión del payload (salvo payload=borrador: B1).
if [ "${RERUN:-}" = true ] && $gated && [ "${LIVE_DRAFT:-}" = false ] &&
  jq -e --arg l "$GATE_LABEL" 'index($l) != null' <<<"${LIVE_LABELS:-[]}" >/dev/null 2>&1; then out true rerun-label true; exit 0; fi
# B1 (revisión independiente): con RERUN y gating, JAMÁS verde por `draft` salvo LIVE_DRAFT=true confirmado. Si el payload (viejo) dice borrador pero el
# dato vivo falta, es ilegible o dice «listo» sin ci:run (p. ej. alguien pulsa «Re-run» sobre el run de borrador de un PR ya listo), el motivo pasa a
# `no-label`: el veredicto es rojo (salvo que el head ya tenga CI verde real). Fail-closed.
if [ "${RERUN:-}" = true ] && $gated && [ "${DRAFT:-}" = true ] && [ "${LIVE_DRAFT:-}" != true ]; then out false no-label false; exit 0; fi
# `labeled` solo cuenta si es ci:run en una PR bajo gating (en cualquier otro caso es no-op, también en borrador y de dependabot/humano:
# ya corren en synchronize, y cada etiqueta que ponga una automatización no debe costar un CI).
if [ "$ac" = labeled ] && ! { [ "${LABEL:-}" = "$GATE_LABEL" ] && $gated && $has_label; }; then out false other-label false; exit 0; fi
if [ "${PR_USER:-}" = 'dependabot[bot]' ]; then out true dependabot false; exit 0; fi
if ! $gated; then out true integration false; exit 0; fi
if [ "${DRAFT:-}" = true ]; then out false draft false; exit 0; fi

case "$ac" in
  opened | reopened | ready_for_review) out true ready "$has_label" ;;
  synchronize) if $has_label; then out true label true; else out false no-label false; fi ;;
  labeled) out true label true ;;
  *) out false no-label false ;;
esac
