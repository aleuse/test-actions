#!/usr/bin/env bash
# ci-profile.sh · resuelve UNA vez por run qué piezas del CI están encendidas (CI_PROFILE + overrides por pieza). Pura (solo env). bash 3.2 compatible.
# Decisión del dueño (L-1936): la metodología CI/CD y las propuestas del plan v3 son el DEFAULT. Mecanismo híbrido (DEFAULTS-ENCENDIDOS.md §4):
#   CI_PROFILE   sin definir / `standar` = flujo nuevo · `legacy` = rollback TOTAL (semántica vieja `vars.X == 'on'` por pieza: sin variables = comportamiento de develop)
#                cualquier otro valor (incluido `legacy ` con espacio) = ERROR VISIBLE (rc 1, ::error::): un rollback que cree haberse hecho y no se hizo es peor que un rojo.
#   CI_<X>       override por pieza: `off` apaga una pieza default-on; `on` enciende una opt-in (clase C). Insensible a mayúsculas como `vars.X == 'on'` de GitHub y SIN recortar:
#                `on `, ` off`, `yes`, `true`, `1`… = ERROR claro (nunca se apaga ni se enciende en silencio). Vacío (variable sin definir) = el default de la pieza.
# Subcomandos:  resolve   escribe `perfil=…` y `<pieza>=on|off` a $GITHUB_OUTPUT (o stdout); con CUALQUIER error no escribe nada, lista TODOS los errores y rc 1.
#               check     solo valida (rc 0/1), para workflows sin job `plan`.   is-on <pieza> rc 0 encendida · 1 apagada · 2 error/pieza desconocida.
#               table     imprime la tabla (pieza|VARIABLE|tipo|default|legacy|clase|razón), fuente única de defaults.
# Como biblioteca (`. ci-profile.sh`): `pc_on <pieza>` (mismo rc que is-on, error a stderr). Los scripts de decisión (ci-plan, ci-trigger, ci-tree-status) la usan, así que script y YAML
# no pueden discrepar. Los workflows sin `plan` llevan la expresión inline `vars.X == 'on' || (vars.CI_PROFILE != 'legacy' && vars.X != 'off')` (default-on) o `vars.X == 'on'` (opt-in);
# ci-expr-guard.test.sh evalúa esas expresiones contra esta tabla. Se edita en devx/tools/ci/ y se copia (prueba de hash).
# Clases: A segura default-on · B default-on en el CÓDIGO (necesita acción del dueño en GitHub antes de la fase B) · C1 opt-in hasta evidencia · C2 opt-in estructural.
# Tipo `mode`: valor off|dry-run|on (solo CI_PIN_BUMP). Columna legacy = valor que tiene la pieza en `legacy` si la variable está vacía.
pc_table() {
  cat <<'TABLE'
gating|CI_GATING|onoff|on|off|B|D-01/D-02: PR de toda rama ≠ main/develop no corre CI en cada push; corre al abrir/listo y con ci:run. Exige `ci-gate` requerido (O3).
draft_red|CI_GATING_DRAFT_RED|onoff|on|on|A|borrador con gating = rojo (el verde de borrador reabría H2); `off` es excepción prohibida (check-draft-red.sh).
tree_skip|TREE_SKIP|onoff|on|off|A|D-05: el push a develop*/main omite la suite si el árbol ya pasó en el PR (tested-tree completo, no parcial).
docs_only|CI_DOCS_ONLY|onoff|on|off|A|D-08 (api; os siempre; front n/a): PR 100 % documentación segura no corre CI; falla cerrado.
static|CI_STATIC|onoff|on|off|B|D-11: lint+security+drift+manifest fusionados en un job `static`; exige `ci-gate` requerido y retirar los requeridos viejos (O3b).
nightly|CI_NIGHTLY|onoff|on|off|B|D-16: nocturno solo con commits nuevos; es la red de T-05 y de tested-tree parcial. Exige dueño y canal de aviso (O6).
red_classifier|CI_RED_CLASSIFIER|onoff|on|off|A|T-08: clasifica rojos (solo lectura, no bloquea).
junit|CI_JUNIT|onoff|on|off|A|O-01: reporters JUnit + artefactos (front/os).
grouped_only|GROUPED_ONLY|onoff|on|off|B|D-03: PR de agent/* sin etiqueta `group` = rojo. Exigirlo es el ruleset (O5); la identidad de L es O4.
integrator_quota|INTEGRATOR_QUOTA|onoff|on|off|B|D-04: cuota de 2 corridas completas/24 h por PR integrador; la 3.ª exige `ci:force` de L (O4).
guards|CI_GUARDS|onoff|on|off|A|T-12: guardas por categoría, informativas (no requeridas).
db_gated|CI_DB_GATED|onoff|on|off|A|T-05 (api): PR sin diff de DB/aios salta 2 specs lentas; tested-tree sale parcial. `off` = siempre la suite completa.
audit_nightly|CI_AUDIT_NIGHTLY|onoff|on|off|A|H03/H07: auditoría nocturna de dependencias+secretos (historial completo con baseline) y alerta por issue; solo lectura. legacy = como main (no existe).
secret_scan|CI_SECRET_SCAN|onoff|on|off|A|H03: gitleaks sobre los commits del PR (job lint); misma versión y config que `standar gate`. legacy = como main (no existe).
log_scan|CI_LOG_SCAN|onoff|on|off|A|O-03 (gateway): escáner de secretos en los logs de lint/test (sale rojo con hallazgos y purga los logs). Valor raro = ERROR (no «encendido» en silencio).
pin_bump|CI_PIN_BUMP|mode|dry-run|off|B|T-13 (os): informe diario de deriva de pines; `on` abre PR borrador (C1: no es default).
arm|CI_ARM|onoff|off|off|C1|D-14: runners arm64; requiere canario de 1 semana en repo privado.
arm_paired|ARM_PAIRED|onoff|off|off|C2|arnés pareado arm vs x64: solo sandbox público.
tree_fresh|TREE_FRESH|onoff|off|off|C1|D-06: estado tree-fresh; sin cola de merge confirmada puede atascar merges.
vitest_noisolate|CI_VITEST_NOISOLATE|onoff|off|off|C1|T-04b (front): isolate:false; falta 1 corrida real con shuffle.
shards6|CI_SHARDS6|onoff|off|off|C1|D-13 (os): 8→6 shards; pesos frescos y 1 corrida real.
fuse_static|CI_FUSE_STATIC|onoff|off|off|C2|D-11 (os): fusiona lint+security; ahorro facturable no demostrado, acoplada a shards6.
test_from_artifact|CI_TEST_FROM_ARTIFACT|onoff|off|off|C1|T-11 (os): test desde el artefacto de build-tests; pasos de producto no concluyentes.
nightly_watch|CI_NIGHTLY_WATCH|onoff|off|off|C2|D-16 (os): vigilancia del nocturno (≈0,25 USD/noche).
pin_bump_cleanup|CI_PIN_BUMP_CLEANUP|onoff|off|off|C2|T-13: borra ramas remotas del bot; solo con orden del dueño (CLAUDE.md §10.3).
TABLE
}

PC_ERRS=""
pc_err() { PC_ERRS="${PC_ERRS}$1"$'\n'; }

# Clasifica $1 sin sustitución de comandos (que recortaría un salto de línea final): PC_CLS = empty|on|off|dry|bad
pc_cls() {
  case "$1" in
    "") PC_CLS=empty ;;
    [oO][nN]) PC_CLS=on ;;
    [oO][fF][fF]) PC_CLS=off ;;
    [dD][rR][yY]-[rR][uU][nN]) PC_CLS=dry ;;
    *) PC_CLS=bad ;;
  esac
}

# Perfil -> PC_PROFILE (standar|legacy); valor inválido: error y se sigue como standar para listar el resto de errores.
pc_profile() {
  local raw=${CI_PROFILE:-}
  case "$raw" in
    "" | [sS][tT][aA][nN][dD][aA][rR]) PC_PROFILE=standar ;;
    [lL][eE][gG][aA][cC][yY]) PC_PROFILE=legacy ;;
    *) PC_PROFILE=standar
       pc_err "CI_PROFILE='$(printf '%s' "$raw" | sed 's/[^[:print:]]/?/g')' no es válido: sin definir o 'standar' = flujo nuevo, 'legacy' = rollback total. No se ignora: un rollback mal escrito no se habría hecho." ;;
  esac
}

# Evalúa una pieza -> PC_VAL (on|off|dry-run) o PC_VAL="" y un error acumulado. rc 2 si la pieza no existe.
pc_eval() {
  local row piece var kind def leg cls why raw
  PC_VAL=""
  row=$(pc_table | awk -F'|' -v p="$1" '$1==p {print; exit}')
  [ -n "$row" ] || { pc_err "pieza desconocida '$1'"; return 2; }
  IFS='|' read -r piece var kind def leg cls why <<<"$row"
  raw=${!var:-}
  pc_cls "$raw"
  case "$kind:$PC_CLS" in
    onoff:on | onoff:off) PC_VAL=$PC_CLS ;;
    onoff:empty) if [ "$PC_PROFILE" = legacy ]; then PC_VAL=$leg; else PC_VAL=$def; fi ;;
    mode:on | mode:off) PC_VAL=$PC_CLS ;;
    mode:dry) PC_VAL=dry-run ;;
    mode:empty) if [ "$PC_PROFILE" = legacy ]; then PC_VAL=$leg; else PC_VAL=$def; fi ;;
    *) if [ "$kind" = mode ]; then
         pc_err "$var='$(printf '%s' "$raw" | sed 's/[^[:print:]]/?/g')' no es válido (pieza $piece): usa off, dry-run u on (sin espacios; sin definir = default)."
       else
         pc_err "$var='$(printf '%s' "$raw" | sed 's/[^[:print:]]/?/g')' no es válido (pieza $piece): usa exactamente on u off (sin espacios; sin definir = default). No se interpreta: un valor raro no apaga ni enciende en silencio."
       fi
       return 1 ;;
  esac
}

# pc_on <pieza> : rc 0 encendida, 1 apagada, 2 error de configuración (mensaje a stderr)
pc_on() {
  PC_ERRS=""; pc_profile; local rc=0
  pc_eval "$1" || rc=$?
  if [ -n "$PC_ERRS" ]; then printf '%s' "$PC_ERRS" | sed 's/^\(.*\)$/::error::ci-profile: \1/' >&2; return 2; fi
  [ "$rc" = 0 ] || return 2
  case "$PC_VAL" in off) return 1 ;; *) return 0 ;; esac
}

pc_all() { # resuelve todas las piezas -> PC_OUT ("clave=valor\n"…); errores en PC_ERRS
  local p; PC_ERRS=""; pc_profile; PC_OUT="profile=$PC_PROFILE"$'\n'
  for p in $(pc_table | cut -d'|' -f1); do
    pc_eval "$p" || true
    [ -z "$PC_VAL" ] || PC_OUT="${PC_OUT}${p}=${PC_VAL}"$'\n'
  done
}

pc_main() {
  case "${1:-}" in
    table) pc_table ;;
    resolve | check)
      pc_all
      if [ -n "$PC_ERRS" ]; then printf '%s' "$PC_ERRS" | sed 's/^\(.*\)$/::error::ci-profile: \1/'; return 1; fi
      if [ "$1" = resolve ]; then printf '%s' "$PC_OUT" >>"${GITHUB_OUTPUT:-/dev/stdout}"; fi ;;
    is-on) pc_on "${2:?pieza}" ;;
    *) echo "uso: $0 resolve|check|table|is-on <pieza>" >&2; return 2 ;;
  esac
}

# ejecutado directamente (no `source`): subcomando
if [ "${BASH_SOURCE[0]}" = "$0" ]; then set -uo pipefail; pc_main "$@"; exit $?; fi
