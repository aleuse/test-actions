#!/usr/bin/env bash
# ci-static-expect.sh · con el plan en run=true, los jobs estáticos que DEBEN haber corrido deben estar en success (un job omitido cuenta como éxito para
# GitHub; aquí no). Entradas: PLAN_RUN CI_STATIC R_LINT R_SECURITY R_DOCS_DRIFT R_CONTRACT R_STATIC (resultados de `needs`).
#   CI_STATIC=on  -> debe estar en success `static`.   Cualquier otro valor (incluido vacío) -> deben estarlo lint, security, docs_drift y contract-manifest.
# Salida: extra=failure (el veredicto se pone rojo) o extra= (nada que añadir). Con PLAN_RUN != true no opina (draft/solo-docs/árbol probado: nada corre).
set -uo pipefail
bad=""
if [ "${PLAN_RUN:-}" = true ]; then
  if [ "${CI_STATIC:-}" = on ]; then
    [ "${R_STATIC:-}" = success ] || bad="static=${R_STATIC:-?}"
  else
    for kv in "lint=${R_LINT:-}" "security=${R_SECURITY:-}" "docs_drift=${R_DOCS_DRIFT:-}" "contract-manifest=${R_CONTRACT:-}"; do
      [ "${kv#*=}" = success ] || bad="$bad $kv"
    done
  fi
fi
if [ -n "$bad" ]; then echo "::error::job estático requerido sin éxito con run=true:${bad}" >&2; echo "extra=failure"; else echo "extra="; fi
