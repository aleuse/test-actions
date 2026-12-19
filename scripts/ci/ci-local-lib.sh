#!/usr/bin/env bash
# Funciones del oraculo local (scripts/ci/ci-local.sh), en fichero aparte para poder probarlas (scripts/ci/test-ci-local-lib.sh).
# Al cargarse no ejecuta nada. Requiere podman (en las pruebas, un podman falso en PATH).
#
#   ci_local_remove_run <run-id> <etiqueta-owner>   borra los pods de ESA ejecucion; rc 0 solo si ls y rm funcionan y, tras
#                                                    borrar, una nueva listada confirma que no queda ninguno.
#   ci_local_volume_in_use <vol>                     rc 0 y lista los contenedores (parados o no) que montan <vol>; rc 1 si
#                                                    ninguno; rc 2 si no se puede comprobar.
#   ci_local_remove_volume <vol> <valor-owner>       borra <vol> solo si lo creo este script (etiqueta ci-local.owner igual),
#                                                    ningun contenedor lo monta y, tras el rm, ya no existe. rc 0 solo entonces.
#   ci_local_verify_bins <tar[.zst]> [sha256]        valida el tar de binarios antes de usarlo (sin extraer): rutas absolutas,
#                                                    `..`, enlaces fuera del destino, tipos no permitidos; hash si se da.
# Limite conocido: la comprobacion "no lo monta nadie" y el rm no son atomicos; otra ejecucion podria montarlo entre ambos.

CI_LOCAL_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

ci_local_remove_run() {
  local run=$1 owner=$2 names rc p fail=0 left
  names=$(podman pod ls --filter "label=ci-local.run-id=$run" --filter "label=$owner" --format '{{.Name}}' 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "ci-local: no se pueden listar los pods de la ejecucion $run (podman rc=$rc): limpieza NO confirmada" >&2
    return 3
  fi
  for p in $names; do
    if ! podman pod rm -f "$p" >/dev/null 2>&1; then
      echo "ci-local: no se pudo borrar el pod $p" >&2; fail=1
    fi
  done
  left=$(podman pod ls --filter "label=ci-local.run-id=$run" --filter "label=$owner" --format '{{.Name}}' 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "ci-local: no se puede verificar el borrado de la ejecucion $run (podman rc=$rc)" >&2; return 3
  fi
  if [ -n "$left" ]; then
    echo "ci-local: siguen existiendo pods de la ejecucion $run: $(echo "$left" | tr '\n' ' ')" >&2; return 1
  fi
  [ "$fail" = 0 ] || return 1
  return 0
}

ci_local_volume_in_use() {
  local out rc
  out=$(podman ps -a --filter "volume=$1" --format '{{.Names}}' 2>/dev/null); rc=$?
  [ "$rc" -eq 0 ] || return 2
  [ -n "$out" ] || return 1
  echo "$out"; return 0
}

ci_local_remove_volume() {
  local vol=$1 owner=$2 lab used rc
  podman volume exists "$vol" >/dev/null 2>&1; rc=$?
  if [ "$rc" = 1 ]; then echo "ci-local: el volumen $vol no existe: nada que borrar"; return 0; fi
  if [ "$rc" != 0 ]; then echo "ci-local: no se puede comprobar si existe $vol (podman rc=$rc): no se borra" >&2; return 2; fi
  lab=$(podman volume inspect "$vol" --format '{{index .Labels "ci-local.owner"}}' 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ]; then echo "ci-local: no se puede inspeccionar el volumen $vol: no se borra" >&2; return 2; fi
  if [ "$lab" != "$owner" ]; then echo "ci-local: el volumen $vol no lleva la etiqueta ci-local.owner=$owner: no se borra" >&2; return 2; fi
  used=$(ci_local_volume_in_use "$vol"); rc=$?
  if [ "$rc" -eq 2 ]; then echo "ci-local: no se puede comprobar si $vol esta en uso: no se borra" >&2; return 2; fi
  if [ "$rc" -eq 0 ]; then echo "ci-local: $vol esta montado por: $(echo "$used" | tr '\n' ' ')- no se borra" >&2; return 1; fi
  if ! podman volume rm "$vol" >/dev/null 2>&1; then echo "ci-local: fallo al borrar el volumen $vol" >&2; return 1; fi
  if podman volume exists "$vol" >/dev/null 2>&1; then echo "ci-local: $vol sigue existiendo tras el rm" >&2; return 1; fi
  return 0
}

ci_local_verify_bins() {
  python3 -I "$CI_LOCAL_LIB_DIR/verify-bins-tar.py" ${2:+--sha256 "$2"} "$1"
}
