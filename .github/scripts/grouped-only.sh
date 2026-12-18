#!/usr/bin/env bash
# grouped-only.sh · D-03. Veredicto del check requerido `grouped-only`. Pura (solo env/jq, sin red): el workflow le pasa los datos ya leidos.
# Entradas: HEAD_REF  LABELS (json ["a","b"])  GROUP_LABELERS (logins separados por coma; vacio = sin verificar quien etiqueta)
#           EVENTS (json: eventos label del PR, [{"event":"labeled|unlabeled","label":"group","actor":"login","created_at":"..."}]; solo se lee si hay GROUP_LABELERS)
#           GROUP_LABEL (defecto: group)
# Salida: state=success|failure y message=...   (en $GITHUB_OUTPUT o stdout)
# Reglas: (prefijo agent/ sin distinguir mayusculas, como startsWith(); logins sin distinguir mayusculas, como GitHub) head que no es agent/* -> success (no aplica). agent/* sin la etiqueta -> failure. Con GROUP_LABELERS: la etiqueta cuenta solo si su
#         ULTIMO evento `labeled` lo puso un login de la lista y no hay un `unlabeled` posterior (si no hay evento verificable -> failure: falla cerrado).
# LIMITE: si L y los agentes usan la MISMA identidad de GitHub (hoy: aleuse), la lista no distingue a nadie y esto degrada a politica (nivel C).
# Idéntico en api/os/front: se edita en devx/tools/ci/ y se copia (prueba de hash).
set -euo pipefail
GL=${GROUP_LABEL:-group}
out() { local o=${GITHUB_OUTPUT:-/dev/stdout}; printf 'state=%s\nmessage=%s\n' "$1" "$2" >>"$o"; }
# startsWith() de Actions (workflow) no distingue mayusculas: el prefijo se compara en minusculas para que `Agent/x` no evada el check.
ref=$(printf '%s' "${HEAD_REF:-}" | tr '[:upper:]' '[:lower:]')
case "$ref" in agent/*) ;; *) out success "no aplica: la rama no es agent/*"; exit 0 ;; esac
if ! jq -e --arg l "$GL" 'index($l) != null' <<<"${LABELS:-[]}" >/dev/null 2>&1; then
  out failure "PR de rama agent/* sin la etiqueta '$GL': los agentes empujan ramas; L abre el PR agrupador y pone '$GL'"; exit 0
fi
if [ -z "${GROUP_LABELERS:-}" ]; then out success "etiqueta '$GL' presente (sin verificar quien la puso: GROUP_LABELERS vacio)"; exit 0; fi
last=$(jq -c --arg l "$GL" '[.[]? | select(.label == $l and (.event == "labeled" or .event == "unlabeled"))] | sort_by(.created_at) | last // empty' <<<"${EVENTS:-[]}" 2>/dev/null || true)
if [ -z "$last" ]; then out failure "etiqueta '$GL' presente pero sin evento verificable (falla cerrado)"; exit 0; fi
if [ "$(jq -r .event <<<"$last")" != labeled ]; then out failure "la etiqueta '$GL' fue quitada despues de ponerse (eventos inconsistentes con las etiquetas)"; exit 0; fi
actor=$(jq -r .actor <<<"$last")
if jq -e --arg a "$actor" --arg list "$GROUP_LABELERS" '($list | split(",") | map(gsub("^\\s+|\\s+$"; "") | ascii_downcase)) | index($a | ascii_downcase) != null' <<<null >/dev/null; then
  out success "etiqueta '$GL' puesta por $actor (autorizado)"
else
  out failure "la etiqueta '$GL' la puso '$actor', que no esta en GROUP_LABELERS: solo L agrupa"
fi
