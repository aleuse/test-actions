#!/usr/bin/env bash
# CI lint de clippy sin refactorizar la deuda existente: los lints actuales quedan en `warn`; falla si hay un
# error de compilacion/clippy o si el numero de avisos localizados SUBE por encima del tope de
# scripts/ci/clippy-baseline.txt (el tope solo baja: al arreglar avisos, actualizar el fichero).
# Cuando el tope llegue a 0, cambiar el job a `cargo clippy ... -- -D warnings` y borrar este script.
# Uso: scripts/ci/clippy-ratchet.sh   (desde cualquier directorio; requiere cargo y clippy)
# Salida sin colores (--color never + se quita ANSI): con CARGO_TERM_COLOR=always el recuento no encontraba avisos y el
# script salia con rc 1 SIN imprimir nada (run 44102759632, job lint). Ningun grep de recuento puede abortar en silencio.
set -euo pipefail
cd "$(dirname "$0")/../.."
bf=${CLIPPY_BASELINE_FILE:-scripts/ci/clippy-baseline.txt}
base=$(tr -d '[:space:]' < "$bf")
[[ "$base" =~ ^[0-9]+$ ]] || { echo "::error file=$bf::tope de clippy invalido: debe ser un entero"; exit 2; }
out=$(mktemp "${TMPDIR:-/tmp}/clippy.XXXXXX")
trap 'rm -f "$out"' EXIT
rc=0
cargo clippy --locked --workspace --all-targets --message-format short --color never > "$out" 2>&1 || rc=$?
sed -i.bak $'s/\x1b\\[[0-9;]*[A-Za-z]//g' "$out" && rm -f "$out.bak"
if [ "$rc" -ne 0 ]; then
  { grep -E '(error|warning)' "$out" || true; } | head -40
  echo "::error::clippy fallo (rc=$rc): error de compilacion o lint deny-by-default. Reproducir: bash scripts/ci/clippy-ratchet.sh"
  exit "$rc"
fi
# Un aviso por ubicacion (archivo:linea:columna: mensaje); las lineas de resumen por crate no cuentan. Solo cuentan los
# crates de ESTE repo (ruta relativa): los de repos hermanos por ruta (standar-ai-gateway fijado por pin) salen con ruta
# absoluta y su deuda no es de este tope (run 44106132329: 44 = 39 propios + 5 del gateway).
warns=$({ grep -E '^[^/ ][^ ]*:[0-9]+:[0-9]+: warning' "$out" || true; } | sort -u)
count=$(printf '%s' "$warns" | grep -c . || true)
echo "clippy: $count avisos (tope $base)"
if [ "$count" -gt "$base" ]; then
  echo "$warns" | head -80
  echo "::error::clippy: $count avisos > tope $base. Arregla los nuevos (no subas el tope). Reproducir: bash scripts/ci/clippy-ratchet.sh"
  exit 1
fi
if [ "$count" -lt "$base" ]; then
  echo "::notice::clippy: $count avisos < tope $base. Baja scripts/ci/clippy-baseline.txt a $count."
fi
