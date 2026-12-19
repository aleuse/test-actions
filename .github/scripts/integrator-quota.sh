#!/usr/bin/env bash
# integrator-quota.sh · D-04. Decide si una corrida completa mas de CI cabe en la cuota de un PR integrador. Pura (solo env/jq/date, sin red).
# Regla (V3 §6): un PR es integrador (y queda limitado) si lleva la etiqueta `integrator` (solo L), supera 20 commits, lleva >= 5 dias abierto
#   o su rama es agent/* (sin distinguir mayusculas, como startsWith() del `if` del workflow). Falla cerrado: sin etiqueta una rama agent/* SE LIMITA; nada exime.
# Un integrador admite como maximo QUOTA (2) corridas completas del CI en WINDOW_H (24) horas; la 3.ª exige la etiqueta `ci:force` (de L; se consume y se registra).
# Entradas: LABELS (json) HEAD_REF (rama del PR) COMMITS CREATED_AT NOW(iso, defecto: ahora) ACTION (opened|reopened|synchronize|ready_for_review|labeled) LABEL (la del evento) HEAD_SHA
#           RUNS (json [{id,created_at,status,conclusion,head_sha}] corridas del CI de ESTA rama en la ventana)
#           FORCE_LABELERS (logins de L; vacio = sin verificar) EVENTS (json de eventos label: {event,label,actor,created_at}; solo con FORCE_LABELERS)
#           QUOTA WINDOW_H INTEGRATOR_COMMITS INTEGRATOR_DAYS (ajustables) CI_FORCE_LABEL (defecto ci:force)
# Cuenta como «completa»: success, failure, timed_out, o aun en curso; NO cuentan cancelled/skipped (cancelacion por concurrency o por esta guarda)
#   ni las corridas en curso del propio HEAD_SHA (es la candidata, la que se esta decidiendo), ni las vivas de OTRO head creadas antes que la candidata (B-1:
#   las cancela el `concurrency` de ci.yml; la API las muestra en curso unos segundos).
# LIMITE (importante 4, aceptado): una corrida cancelada por `concurrency` tarde (casi completa) no cuenta aunque ya costo minutos; solo se acota el numero de
#   corridas COMPLETAS. Para contar el costo hace falta run_started_at/duracion; no se implementa (activacion: si el sandbox/CI real mide cancelaciones tardias frecuentes).
# Salida: integrator= used= quota= verdict=allow|block|forced action=none|cancel|rerun|consume|unlabel reason=
# LOGINS: FORCE_LABELERS se compara sin distinguir mayusculas (GitHub no las distingue), igual que GROUP_LABELERS en grouped-only.sh.
# LIMITE: `ci:force` solo es de L si L y los agentes usan identidades distintas (FORCE_LABELERS); con identidad compartida degrada a politica.
# Idéntico en api/os/front: se edita en devx/tools/ci/ y se copia (prueba de hash).
set -euo pipefail
out() { local o=${GITHUB_OUTPUT:-/dev/stdout}; printf 'integrator=%s\nused=%s\nquota=%s\nverdict=%s\naction=%s\nreason=%s\n' "$1" "$2" "$QUOTA" "$3" "$4" "$5" >>"$o"; }
QUOTA=${QUOTA:-2}; WIN=${WINDOW_H:-24}; MAXC=${INTEGRATOR_COMMITS:-20}; MAXD=${INTEGRATOR_DAYS:-5}; FL=${CI_FORCE_LABEL:-ci:force}
iso2s() { date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null || date -u -d "$1" +%s; }   # macOS | GNU
now=$(iso2s "${NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}")
labels=${LABELS:-[]}; has() { jq -e --arg l "$1" 'index($l) != null' <<<"$labels" >/dev/null 2>&1; }
ac=${ACTION:-}
href=$(printf '%s' "${HEAD_REF:-}" | tr '[:upper:]' '[:lower:]')

integrator=false
if has integrator; then integrator=true
elif [ "${href#agent/}" != "$href" ]; then integrator=true
elif [ "${COMMITS:-0}" -gt "$MAXC" ] 2>/dev/null; then integrator=true
elif [ -n "${CREATED_AT:-}" ] && [ $(( (now - $(iso2s "$CREATED_AT")) / 86400 )) -ge "$MAXD" ]; then integrator=true; fi
$integrator || { out false 0 allow none not-integrator; exit 0; }

since=$((now - WIN * 3600))
# jq no parsea fechas locales de forma portable en todas las versiones: calculamos en bash el corte y filtramos por texto ISO comparable
since_iso=$(date -u -r "$since" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$since" +%Y-%m-%dT%H:%M:%SZ)
# B-1: la candidata es la corrida aun viva del HEAD_SHA; una corrida viva de OTRO head creada ANTES que ella la cancela el `concurrency` de ci.yml
# (la API la muestra en curso/cola unos segundos): no es gasto y no puede producir un falso bloqueo en una rafaga de pushes.
used=$(jq --arg since "$since_iso" --arg head "${HEAD_SHA:-}" '
  ([ .[]? | select(.head_sha == $head and .status != "completed") | .created_at ] | max) as $cand
  | [ .[]? | select(.created_at > $since)
         | select(.status != "completed" and .head_sha == $head | not)
         | select((.status == "completed") or ($cand == null) or (.created_at >= $cand))
         | select((.status != "completed") or (.conclusion | IN("success","failure","timed_out"))) ] | length' <<<"${RUNS:-[]}" 2>/dev/null) || { out true 0 block cancel runs-invalido; exit 0; }

if [ "$used" -lt "$QUOTA" ]; then
  # `ci:force` con cuota libre no hace falta: se retira para que no quede como autorizacion latente de una corrida futura
  if has "$FL"; then out true "$used" allow unlabel force-label-unneeded; else out true "$used" allow none within-quota; fi
  exit 0
fi

# cuota agotada: solo pasa con ci:force de L
forced=false
if has "$FL"; then
  forced=true
  if [ -n "${FORCE_LABELERS:-}" ]; then
    last=$(jq -c --arg l "$FL" '[.[]? | select(.label == $l and (.event == "labeled" or .event == "unlabeled"))] | sort_by(.created_at) | last // empty' <<<"${EVENTS:-[]}" 2>/dev/null || true)
    actor=$([ -n "$last" ] && [ "$(jq -r .event <<<"$last")" = labeled ] && jq -r .actor <<<"$last" || true)
    jq -e --arg a "${actor:-}" --arg list "$FORCE_LABELERS" '$a != "" and (($list | split(",") | map(gsub("^\\s+|\\s+$"; "") | ascii_downcase)) | index($a | ascii_downcase) != null)' <<<null >/dev/null 2>&1 || forced=false
  fi
fi
if $forced; then
  if [ "$ac" = labeled ] && [ "${LABEL:-}" = "$FL" ]; then out true "$used" forced rerun force-label-reruns
  elif [ "$ac" = labeled ]; then out true "$used" forced none force-label-kept   # `labeled` de OTRA etiqueta: no arranca CI, no se quema la autorizacion de L
  else out true "$used" forced consume force-label-present; fi
  exit 0
fi
has "$FL" && why=force-unauthorized || why=quota-exceeded
# solo hay algo que cancelar si el evento arranco un CI (labeled y otros eventos no lo arrancan)
case "$ac" in opened | reopened | synchronize | ready_for_review) out true "$used" block cancel "$why" ;; *) out true "$used" block none "$why-no-run" ;; esac
