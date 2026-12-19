#!/usr/bin/env bash
# T-11 (os, APAGADO: solo con vars.CI_TEST_FROM_ARTIFACT=on): el job `test` consume los ejecutables de build-tests (artefacto
# aios-test-bins, scripts/ci/pack-test-bins.sh) en vez de recompilar el workspace. Sustituye a los `cargo test` del job.
#   verify <exes-file>                        cada ejecutable listado existe, es ELF y de la arquitectura de ESTE host (falla cerrado)
#   run-target <exes-file> <crate> <objetivo> ejecuta el test target `<objetivo>` (= `cargo test --test <objetivo>`); exige '1 passed'
#   run-exact <exes-file> <crate> <prueba> [--ignored]
#                                             ejecuta UNA prueba exacta (= `cargo test --lib -- [--ignored] --exact`); exige '1 passed'
# <exes-file> = target/ci-exes.txt (`manifest ejecutable` por linea). Nunca compila. T11_HOST_ARCH sustituye a `uname -m` (solo pruebas).
set -euo pipefail
err() { echo "::error title=test-from-artifact::$*"; }
die() { err "$*"; exit 1; }
cmd=${1:-}; [ -n "$cmd" ] || { echo "uso: $0 verify|run-target|run-exact ..." >&2; exit 2; }
shift

host_machine() { # e_machine esperado (byte bajo, hex)
  case "${T11_HOST_ARCH:-$(uname -m)}" in
    x86_64 | amd64) echo 3e ;;
    aarch64 | arm64) echo b7 ;;
    *) return 1 ;;
  esac
}
elf_machine() { # $1 fichero -> e_machine (2 bytes little-endian, hex) o error si no es ELF
  [ "$(od -An -tx1 -N4 "$1" | tr -d ' \n')" = 7f454c46 ] || return 1
  od -An -tx1 -j18 -N2 "$1" | tr -d ' \n'
}

do_verify() {
  local f=${1:-} want n=0 m manifest exe
  [ -n "$f" ] && [ -f "$f" ] || die "falta la lista de ejecutables ($f): el artefacto no es el de build-tests"
  want=$(host_machine) || die "arquitectura del host desconocida (${T11_HOST_ARCH:-$(uname -m)}): no se puede comprobar el artefacto"
  while read -r manifest exe || [ -n "${manifest:-}" ]; do
    [ -n "${exe:-}" ] || continue
    [ -x "$exe" ] || die "ejecutable ausente o no ejecutable: $exe (el artefacto no coincide con la ruta de checkout)"
    m=$(elf_machine "$exe") || die "no es ELF: $exe"
    [ "$m" = "${want}00" ] || die "arquitectura del artefacto distinta de la del runner ($exe: e_machine=$m, host=${T11_HOST_ARCH:-$(uname -m)}): build-tests y test deben usar el mismo selector ARM"
    n=$((n + 1))
  done < "$f"
  [ "$n" -gt 0 ] || die "la lista de ejecutables esta vacia"
  echo "artefacto verificado: $n ejecutables, arquitectura del host"
}

crate_exes() { # $1 exes-file $2 crate -> `dir exe` de los ejecutables del crate
  local manifest exe
  while read -r manifest exe || [ -n "${manifest:-}" ]; do
    [ -n "${exe:-}" ] || continue
    [ "$(basename "$(dirname "$manifest")")" = "$2" ] && echo "$(dirname "$manifest") $exe"
  done < "$1"
  return 0
}

run_one() { # $1 dir $2 exe, resto = argumentos del ejecutable (cwd = dir del crate, como `cargo test`)
  local dir=$1 exe=$2 out rc=0; shift 2
  out=$(cd "$dir" && "$exe" "$@" 2>&1) || rc=$?
  # NB-3: en verde, la cola; en rojo, la salida COMPLETA (como el `cargo test` original), para diagnosticar sin re-ejecutar.
  if [ "$rc" -eq 0 ] && echo "$out" | grep -q "test result: ok. 1 passed"; then echo "$out" | tail -8; return 0; fi
  echo "$out"
  [ "$rc" -eq 0 ] || die "$(basename "$exe") salio con rc=$rc"
  die "$(basename "$exe") no ejecuto exactamente 1 prueba en verde"
}

do_run_target() {
  local f=${1:?exes-file} crate=${2:?crate} target=${3:?objetivo} dir exe hits=() base
  while read -r dir exe || [ -n "${dir:-}" ]; do
    base=$(basename "$exe")
    case "$base" in "$target"-*) hits+=("$dir $exe") ;; esac
  done < <(crate_exes "$f" "$crate")
  [ "${#hits[@]}" -eq 1 ] || die "objetivo '$target' de $crate: ${#hits[@]} ejecutables en el artefacto (se esperaba 1)"
  read -r dir exe <<< "${hits[0]}"
  run_one "$dir" "$exe"
}

do_run_exact() {
  local f=${1:?exes-file} crate=${2:?crate} name=${3:?prueba} ign=${4:-} dir exe hits=() flag=()
  [ -z "$ign" ] || [ "$ign" = --ignored ] || { echo "uso: run-exact <exes> <crate> <prueba> [--ignored]" >&2; exit 2; }
  [ -z "$ign" ] || flag=(--ignored)
  while read -r dir exe || [ -n "${dir:-}" ]; do
    if (cd "$dir" && "$exe" --list --format terse ${flag[@]+"${flag[@]}"}) 2>/dev/null | grep -qxF "$name: test"; then hits+=("$dir $exe"); fi
  done < <(crate_exes "$f" "$crate")
  [ "${#hits[@]}" -eq 1 ] || die "prueba '$name' de $crate: listada en ${#hits[@]} ejecutables del artefacto (se esperaba 1)"
  read -r dir exe <<< "${hits[0]}"
  run_one "$dir" "$exe" ${flag[@]+"${flag[@]}"} --exact "$name" --nocapture
}

case "$cmd" in
  verify) do_verify "$@" ;;
  run-target) do_run_target "$@" ;;
  run-exact) do_run_exact "$@" ;;
  *) echo "uso: $0 verify|run-target|run-exact ..." >&2; exit 2 ;;
esac
