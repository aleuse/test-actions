#!/usr/bin/env bash
# H07 · Alerta por evento cuando un workflow PROGRAMADO (cron / dispatch) termina en rojo: abre o actualiza UN issue
# por workflow (titulo estable, etiqueta `ci-alert`). Idempotente: el mismo run no comenta dos veces y un workflow
# con issue abierto nunca genera un segundo issue. No cierra, edita ni borra nada (el cierre es del humano que triagea).
# Entradas (entorno; las rellena .github/workflows/ci-alert.yml desde github.event.workflow_run):
#   GH_TOKEN (issues: write)  REPO (owner/repo)  WORKFLOW_NAME  RUN_ID  RUN_URL  HEAD_SHA  EVENT  CONCLUSION
# Solo alerta con CONCLUSION=failure y EVENT en {schedule, workflow_dispatch}; todo lo demas sale 0 sin tocar gh.
# Regla «3 dias seguidos en rojo = bloqueante» (ALERT_BLOCK_DAYS, defecto 3): se CALCULA con la fecha de creacion del issue abierto
# (un issue abierto = sigue en rojo desde entonces): al comentar un rojo nuevo con el issue abierto desde >= N dias, se anade la
# etiqueta `ci-blocker` (gh issue edit --add-label: solo anade, nunca quita ni cierra) y el comentario lo dice. createdAt ilegible: no bloquea.
# rc: 0 ok/no aplica · 1 fallo de gh (el job queda rojo, visible; NO crea nada si no pudo listar) · 2 entrada invalida.
# Prueba: ci-alert-issue.test.sh (doble de gh). Copia identica en cada repo: .github/scripts/ci-alert-issue.sh
set -uo pipefail
LABEL=${ALERT_LABEL:-ci-alert}
BLOCK_LABEL=${ALERT_BLOCK_LABEL:-ci-blocker}
BLOCK_DAYS=${ALERT_BLOCK_DAYS:-3}
case "$BLOCK_DAYS" in ''|*[!0-9]*) BLOCK_DAYS=3 ;; esac
GH=${GH_BIN:-gh}
CONCLUSION=${CONCLUSION:-}; EVENT=${EVENT:-}
case "$CONCLUSION" in failure) ;; *) echo "ci-alert: conclusion='$CONCLUSION' (no es rojo): nada que hacer"; exit 0 ;; esac
case "$EVENT" in schedule|workflow_dispatch) ;; *) echo "ci-alert: evento '$EVENT' no es programado: nada que hacer"; exit 0 ;; esac

REPO=${REPO:-}; RUN_ID=${RUN_ID:-}; RUN_URL=${RUN_URL:-}; HEAD_SHA=${HEAD_SHA:-}
# el nombre lo escribe quien edita el workflow: una sola linea, sin caracteres de control ni backticks/$ (va a un titulo y a un cuerpo markdown)
WORKFLOW_NAME=$(printf '%s' "${WORKFLOW_NAME:-}" | tr '\r\n\t' '   ' | tr -d '`$\000-\037' | sed -e 's/  */ /g' -e 's/^ //' -e 's/ $//' | cut -c1-120)
[ -n "$REPO" ] || { echo "ci-alert: falta REPO" >&2; exit 2; }
[ -n "$WORKFLOW_NAME" ] || { echo "ci-alert: falta WORKFLOW_NAME" >&2; exit 2; }
case "$RUN_ID" in ''|*[!0-9]*) echo "ci-alert: RUN_ID invalido ('$RUN_ID')" >&2; exit 2 ;; esac
case "$HEAD_SHA" in *[!0-9a-fA-F]*) HEAD_SHA="" ;; esac
case "$RUN_URL" in http*|"") ;; *) RUN_URL="" ;; esac
[ -n "$RUN_URL" ] || RUN_URL="https://github.com/$REPO/actions/runs/$RUN_ID"

TITLE="[$LABEL] $WORKFLOW_NAME en rojo"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
MARK="run/$RUN_ID"   # marca de idempotencia dentro del cuerpo/comentarios

# 1) buscar el issue ABIERTO con ese titulo exacto. Si no se puede listar: rojo visible y no se crea nada (evita duplicados).
if ! "$GH" issue list --repo "$REPO" --label "$LABEL" --state open --limit 200 --json number,title > "$TMP/list.json" 2>"$TMP/err"; then
  echo "ci-alert: no pude listar issues: $(head -c 300 "$TMP/err")" >&2; exit 1
fi
NUM=$(jq -r --arg t "$TITLE" '[.[] | select(.title==$t)] | sort_by(.number) | .[0].number // empty' "$TMP/list.json" 2>/dev/null) \
  || { echo "ci-alert: respuesta de gh ilegible" >&2; exit 1; }

DETAIL="- Workflow: $WORKFLOW_NAME
- Run: [$MARK]($RUN_URL)
- Evento: $EVENT
- Commit: ${HEAD_SHA:-desconocido}
- Fecha (UTC): $(date -u +%Y-%m-%dT%H:%MZ)"

if [ -n "$NUM" ]; then
  # 2) ya hay issue abierto: comentar una sola vez por run
  if ! "$GH" issue view "$NUM" --repo "$REPO" --json body,comments,createdAt > "$TMP/view.json" 2>"$TMP/err"; then
    echo "ci-alert: no pude leer el issue #$NUM: $(head -c 300 "$TMP/err")" >&2; exit 1
  fi
  if jq -e --arg m "$MARK" '([.body] + [.comments[]?.body]) | map(select(. != null and contains($m))) | length > 0' "$TMP/view.json" >/dev/null 2>&1; then
    echo "ci-alert: el run $RUN_ID ya esta registrado en #$NUM: nada que hacer"; exit 0
  fi
  # dias en rojo = edad del issue abierto (jq fromdateiso8601 es portable: sin date -d)
  DAYS=$(jq -r 'try ((now - (.createdAt | fromdateiso8601)) / 86400 | floor) catch ""' "$TMP/view.json" 2>/dev/null || true)
  BLOCKER=0
  case "$DAYS" in ''|*[!0-9-]*) ;; *) [ "$DAYS" -ge "$BLOCK_DAYS" ] && BLOCKER=1 ;; esac
  if [ "$BLOCKER" = 1 ]; then
    printf 'Sigue en rojo. **BLOQUEANTE** (%s dias en rojo; la regla es %s): bloquea el cierre hasta resolverlo.\n\n%s\n' "$DAYS" "$BLOCK_DAYS" "$DETAIL" > "$TMP/body.md"
  else
    printf 'Sigue en rojo.\n\n%s\n' "$DETAIL" > "$TMP/body.md"
  fi
  # primero la etiqueta, luego el comentario: si el comentario falla, el reintento (mismo run) vuelve a intentar ambos
  if [ "$BLOCKER" = 1 ]; then
    "$GH" label create "$BLOCK_LABEL" --repo "$REPO" --color 5319E7 --description "Workflow programado en rojo >= $BLOCK_DAYS dias: bloqueante de cierre" >/dev/null 2>&1 || true
    "$GH" issue edit "$NUM" --repo "$REPO" --add-label "$BLOCK_LABEL" >/dev/null 2>"$TMP/err" \
      || { echo "ci-alert: no pude marcar #$NUM como bloqueante: $(head -c 300 "$TMP/err")" >&2; exit 1; }
  fi
  "$GH" issue comment "$NUM" --repo "$REPO" --body-file "$TMP/body.md" >/dev/null 2>"$TMP/err" \
    || { echo "ci-alert: no pude comentar #$NUM: $(head -c 300 "$TMP/err")" >&2; exit 1; }
  echo "ci-alert: comentado #$NUM ($WORKFLOW_NAME, run $RUN_ID)${DAYS:+ · $DAYS dias en rojo}"; exit 0
fi

# 3) no hay issue abierto: asegurar la etiqueta (si ya existe, gh falla y se ignora) y crearlo
"$GH" label create "$LABEL" --repo "$REPO" --color B60205 --description "Workflow programado en rojo (alerta automatica)" >/dev/null 2>&1 || true
cat > "$TMP/body.md" <<BODY
Un workflow programado terminó en rojo. Este issue es **único por workflow**: los rojos siguientes se añaden como comentario; cierra el issue cuando esté resuelto (el siguiente rojo abre uno nuevo).

$DETAIL

Regla de la metodología: un cron en rojo se triagea en ≤ 1 día hábil; 3 días seguidos en rojo es bloqueante de cierre.
BODY
"$GH" issue create --repo "$REPO" --title "$TITLE" --label "$LABEL" --body-file "$TMP/body.md" 2>"$TMP/err" \
  || { echo "ci-alert: no pude crear el issue: $(head -c 300 "$TMP/err")" >&2; exit 1; }
echo "ci-alert: issue creado ($WORKFLOW_NAME, run $RUN_ID)"
