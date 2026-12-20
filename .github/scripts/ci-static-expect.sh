#!/usr/bin/env bash
# ci-static-expect.sh · con el plan en run=true, los jobs estáticos que DEBEN haber corrido deben estar en success (un job omitido cuenta como éxito para
# GitHub; aquí no). Entradas: PLAN_RUN CI_STATIC R_TYPECHECK R_CONTRACT R_AUDIT R_MANIFEST R_STATIC (resultados de `needs`).
#   static encendido (DEFECTO; CI_STATIC sin definir/on) -> debe estar en success `static`.   Apagado (CI_STATIC=off o CI_PROFILE=legacy) -> deben estarlo type-check, contract, audit y contract-manifest.
# Salida: extra=failure (el veredicto se pone rojo) o extra= (nada que añadir). Con PLAN_RUN != true no opina (draft/solo-docs/árbol probado: nada corre).
set -uo pipefail
# Interruptor vía ci-profile.sh (flujo nuevo POR DEFECTO, L-1936): `static` ENCENDIDO salvo CI_STATIC=off o CI_PROFILE=legacy; mismas reglas de mayúsculas que `vars.CI_STATIC == 'on'` de GitHub
# (on/ON/On/oN; sin recortar). Un valor raro (`on `, `yes`) o un CI_PROFILE inválido es ERROR de configuración: aquí sale en ROJO (extra=failure), nunca asume un modo.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ci-profile.sh"
rc=0; pc_on static || rc=$?
case $rc in 0) mode=on ;; 1) mode=off ;; *) echo "::error::interruptores de CI inválidos (CI_STATIC/CI_PROFILE): el veredicto no puede saber qué jobs estáticos debían correr" >&2; echo "extra=failure"; exit 0 ;; esac
bad=""
if [ "${PLAN_RUN:-}" = true ]; then
  if [ "$mode" = on ]; then
    [ "${R_STATIC:-}" = success ] || bad="static=${R_STATIC:-?}"
  else
    for kv in "type-check=${R_TYPECHECK:-}" "contract=${R_CONTRACT:-}" "audit=${R_AUDIT:-}" "contract-manifest=${R_MANIFEST:-}"; do
      [ "${kv#*=}" = success ] || bad="$bad $kv"
    done
  fi
fi
if [ -n "$bad" ]; then echo "::error::job estático requerido sin éxito con run=true:${bad}" >&2; echo "extra=failure"; else echo "extra="; fi
