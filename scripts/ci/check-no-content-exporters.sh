#!/usr/bin/env bash
# Guarda de solo lectura: falla (rc=1) si Cargo.lock incorpora crates de exportadores de contenido (trazas/prompts a un
# SaaS o colector externo). El exportador de la v1 es hash_only (S33.1): el contenido no sale del núcleo por crates de
# terceros. Lista prohibida: nombres exactos de paquete en `name = "..."` del lock. Un crate core de OpenTelemetry
# (`opentelemetry`, `opentelemetry_sdk`) no exporta contenido y no está en la lista.
# Uso: bash scripts/ci/check-no-content-exporters.sh [ruta/a/Cargo.lock]   (por defecto: Cargo.lock de la raíz del repo)
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2

# Crates prohibidos (un nombre por línea). Ampliar aquí si el spec prohíbe otro exportador.
PROHIBITED_CRATES="
langfuse
langfuse-client
langfuse-rs
opentelemetry-otlp
opentelemetry-jaeger
opentelemetry-zipkin
opentelemetry-stdout
opentelemetry-datadog
"

lock=${1:-Cargo.lock}
if [ ! -f "$lock" ]; then
  echo "::error title=no-content-exporters::no existe el lock: $lock" >&2
  exit 2
fi

names=$(sed -n 's/^name = "\(.*\)"$/\1/p' "$lock" | LC_ALL=C sort -u)
found=$(printf '%s\n' "$names" | grep -Fxf <(printf '%s\n' "$PROHIBITED_CRATES" | sed '/^$/d') || true)

if [ -n "$found" ]; then
  while IFS= read -r c; do
    echo "::error title=no-content-exporters::$lock incorpora el crate prohibido '$c' (exportador de contenido; ver S33.1 hash_only)" >&2
  done <<< "$found"
  exit 1
fi
echo "ok: $lock sin crates de exportadores de contenido"
exit 0
