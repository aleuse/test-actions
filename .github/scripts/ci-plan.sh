#!/usr/bin/env bash
# ci-plan.sh · decide si el CI corre en este evento. Pura (solo env); salida run=/reason=/consume= a $GITHUB_OUTPUT (o stdout).
# Entradas: EVENT_NAME ACTION DRAFT HEAD_REF PR_USER LABEL LABELS(json) CI_GATING CI_GATING_HUMANS TREE_SKIP TESTED RERUN LIVE_DRAFT LIVE_LABELS(json) CI_DOCS_ONLY DOCS_ONLY.
# CI_GATING != "on" (sin definir, vacío, otro valor) => comportamiento de siempre: todo corre. `ci.yml` NO lleva `labeled`/`ready_for_review`
# en su trigger (L-1928: un run no-op de esos eventos puede dejar mergeable un head rojo); con el gating encendido los reanuda
# `ci-trigger.yml` (D-01 diseño B2): añade/lee `ci:run` y hace `gh run rerun` del run `pull_request` del head, que sigue siendo el MISMO
# run (misma suite de checks, evento pull_request: sí cuenta para el check requerido; los checks de un `workflow_dispatch` NO cuentan, doc de
# GitHub «Troubleshooting required status checks»). Un re-run conserva el payload original, por eso con RERUN=true (run_attempt > 1) el
# workflow aporta el estado VIVO del PR (LIVE_DRAFT, LIVE_LABELS) y una PR bajo gating, lista y con ci:run viva corre y consume la etiqueta.
# Las acciones `labeled`/`ready_for_review` (y su rama `labeled` de abajo) solo llegarían si alguien las añade al trigger de ci.yml: no hacerlo.
# Idéntico en api/os/front: se edita en devx/tools/ci/ y se copia (prueba de hash).
set -euo pipefail
GATE_LABEL=ci:run
out() { # run reason consume
  local o=${GITHUB_OUTPUT:-/dev/stdout}
  printf 'run=%s\nreason=%s\nconsume=%s\n' "$1" "$2" "$3" >>"$o"
}
ev=${EVENT_NAME:-}; ac=${ACTION:-}; labels=${LABELS:-[]}

if [ "$ev" != pull_request ]; then
  # Solo el push puede omitirse, y solo si TREE_SKIP=on y el árbol ya se probó en el PR (estado tested-tree).
  if [ "$ev" = push ] && [ "${TREE_SKIP:-}" = on ] && [ "${TESTED:-}" = true ]; then out false tested-tree false; else out true always false; fi
  exit 0
fi

# D-08 (api): PR cuyo diff COMPLETO es solo documentacion segura (ci-docs-only.sh) no corre CI. Interruptor propio CI_DOCS_ONLY=on, independiente de
# CI_GATING; DOCS_ONLY debe ser exactamente `true` (vacio/otro valor/error del calculo => corre todo). No se usa `paths-ignore`: el job `plan` siempre
# corre, `ci-gate` da verde por diseño y los checks requeridos de los jobs omitidos cuentan como exito solo porque ESTA decision es correcta.
if [ "${CI_DOCS_ONLY:-}" = on ] && [ "${DOCS_ONLY:-}" = true ]; then out false docs-only false; exit 0; fi

if [ "${CI_GATING:-}" != on ]; then
  case "$ac" in labeled | ready_for_review) out false noop-off false ;; *) out true gating-off false ;; esac
  exit 0
fi

has_label=false
jq -e --arg l "$GATE_LABEL" 'index($l) != null' <<<"$labels" >/dev/null 2>&1 && has_label=true

# ¿Está esta PR bajo gating? Dependabot nunca; agentes siempre; humanos solo con CI_GATING_HUMANS=on.
gated=false
if [ "${PR_USER:-}" != 'dependabot[bot]' ]; then
  case "${HEAD_REF:-}" in agent/*) gated=true ;; *) [ "${CI_GATING_HUMANS:-}" = on ] && gated=true ;; esac
fi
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
if ! $gated; then out true human false; exit 0; fi
if [ "${DRAFT:-}" = true ]; then out false draft false; exit 0; fi

case "$ac" in
  opened | reopened | ready_for_review) out true ready "$has_label" ;;
  synchronize) if $has_label; then out true label true; else out false no-label false; fi ;;
  labeled) out true label true ;;
  *) out false no-label false ;;
esac
