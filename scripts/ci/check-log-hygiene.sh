#!/usr/bin/env bash
# Guarda de higiene de logs (ratchet): cuenta los `eprintln!` de codigo NO-test de aios-core y stos y falla si crece
# respecto de scripts/ci/log-hygiene-baseline.txt (formato: "<ruta> <n>" por archivo; el total no puede subir y ningun
# archivo puede superar su tope; un archivo nuevo tiene tope 0). Un eprintln! con cuerpo de prompt/respuesta fugaria
# contenido a CloudWatch: el canal seguro es serve/log.rs (log::event).
# Sumidero unico (justificado, +1 en el total): aios-obs (crates/aios-obs/src/line.rs, `emit_line`) es el UNICO
# eprintln! no-test de aios-obs y es el canal de salida de toda linea de la fachada. Solo acepta `Line` (no hay constructor
# desde &str libre). Mueve el eprintln de serve/log.rs (ya en emit_line): el total es 54 (51 de la base previa + signal.rs, doc_signal.rs y workspace_init.rs: solo metadatos
# outcome/reason/bytes/ms/ids, sin contenido de prompt ni de respuesta; release 5b).
# Binario lane-runner (ENT-6, crates/stos/src/bin/lane_runner.rs): +2 justificados (total 57); solo emiten el nombre de la variable de entorno invalida y el aviso de plazo vencido, sin contenido de prompt ni de respuesta.
# Excluye: tests/, examples/, support/, archivos *test*/*tests*, los bloques `#[cfg(test)] mod x { }` de nivel superior,
# lineas precedidas por `#[cfg(test)]` y comentarios. Bajar el tope se hace a mano editando la baseline (o --update).
# Uso: bash scripts/ci/check-log-hygiene.sh [--update]        Variables: LOG_HYGIENE_BASELINE, LOG_HYGIENE_ROOT.
set -uo pipefail
cd "${LOG_HYGIENE_ROOT:-$(dirname "$0")/../..}"
base=${LOG_HYGIENE_BASELINE:-scripts/ci/log-hygiene-baseline.txt}
err() { echo "::error title=log-hygiene::$*"; }

count_file() { # imprime el numero de eprintln! no-test de un archivo
  awk '
    skip { if ($0 ~ /^}/) skip = 0; next }                 # dentro de un `#[cfg(test)] mod x { ... }` de nivel superior
    prev_cfg && /^mod[ \t]/ { prev_cfg = 0; if ($0 !~ /;[ \t]*$/) skip = 1; next }   # `mod x;` no abre bloque
    /^[ \t]*\/\// { next }                                  # comentario
    /eprintln!/ && !prev_cfg { n++ }
    { prev_cfg = ($0 ~ /^[ \t]*#\[cfg\(test\)\][ \t]*$/) ? 1 : 0 }
    END { print n + 0 }' "$1"
}

cur=$(mktemp "${TMPDIR:-/tmp}/lh.XXXXXX"); trap 'rm -f "$cur"' EXIT
git ls-files 'crates/aios-core/src/*.rs' 'crates/stos/src/*.rs' 'crates/aios-obs/src/*.rs' \
  | grep -vE '(^|/)(tests?|examples|support)/|tests?(_block)?(\.pending)?\.rs$|_test(s)?_|test_support|_tests?\.' \
  | LC_ALL=C sort | while read -r f; do
      n=$(count_file "$f"); [ "$n" -gt 0 ] && echo "$f $n"
    done > "$cur"

if [ "${1:-}" = "--update" ]; then cp "$cur" "$base"; echo "baseline actualizada: $(awk '{s+=$2} END{print s+0}' "$base") eprintln!"; exit 0; fi
[ -f "$base" ] || { err "falta $base (genera con --update)"; exit 1; }

bad=0
while read -r f n; do
  max=$(awk -v f="$f" '$1==f {print $2}' "$base"); max=${max:-0}
  if [ "$n" -gt "$max" ]; then
    err "$f: $n eprintln! no-test (tope $max). Usa log::event (serve/log.rs) sin contenido de prompt/respuesta, o justifica subir la baseline a mano."
    git grep -n 'eprintln!' -- "$f" | sed 's/^/    /'
    bad=1
  fi
done < "$cur"
tc=$(awk '{s+=$2} END{print s+0}' "$cur"); tb=$(awk '{s+=$2} END{print s+0}' "$base")
[ "$tc" -gt "$tb" ] && { err "total $tc > baseline $tb"; bad=1; }
[ "$bad" = 0 ] && echo "log-hygiene: $tc eprintln! no-test (tope $tb)"
exit $bad
