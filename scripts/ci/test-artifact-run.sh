#!/usr/bin/env bash
# T-11 (os): pruebas de scripts/ci/artifact-run.sh (el job `test` desde el artefacto de build-tests). Sin red ni compilador:
# ejecutables de juguete (ELF falsos para `verify`, scripts para `run-*`). Uso: bash scripts/ci/test-artifact-run.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
S=scripts/ci/artifact-run.sh
fail=0; ok() { echo "ok   - $1"; }; ko() { echo "FAIL - $1"; fail=1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/tfa.XXXXXX"); trap 'rm -rf "$T"' EXIT
[ -f "$S" ] || { ko "existe $S"; exit 1; }

# ELF falso: magia 7f 45 4c 46, relleno hasta el offset 18 y e_machine little-endian (3e 00 = x86_64, b7 00 = aarch64).
elf() { { printf '\x7fELF'; printf '\x02\x01\x01\x00'; printf '\x00%.0s' 1 2 3 4 5 6 7 8; printf '\x03\x00'; printf "\\x$2\\x00"; printf '\x00%.0s' 1 2 3 4 5 6 7 8; } > "$1"; chmod +x "$1"; }
mkdir -p "$T/crates/a" "$T/crates/b"
elf "$T/crates/a/a-1" 3e; elf "$T/crates/b/b-1" 3e
printf '%s %s\n%s %s\n' "$T/crates/a/Cargo.toml" "$T/crates/a/a-1" "$T/crates/b/Cargo.toml" "$T/crates/b/b-1" > "$T/exes.txt"

# --- verify: la arquitectura del artefacto debe ser la del que lo consume (falso verde de ARM/x64) ---
T11_HOST_ARCH=x86_64 bash $S verify "$T/exes.txt" >/dev/null 2>&1 && ok "verify: ELF x86_64 en host x86_64 -> rc 0" || ko "verify: x86_64 en x86_64"
T11_HOST_ARCH=aarch64 bash $S verify "$T/exes.txt" >/dev/null 2>&1 && ko "verify: ELF x86_64 en host aarch64 debe fallar" || ok "verify: ELF x86_64 en host aarch64 -> rc != 0"
o=$(T11_HOST_ARCH=aarch64 bash $S verify "$T/exes.txt" 2>&1); echo "$o" | grep -q '::error' && echo "$o" | grep -qi 'arquitectura' && ok "verify: el error nombra la arquitectura" || ko "verify: mensaje de arquitectura ($o)"
elf "$T/crates/b/b-1" b7
T11_HOST_ARCH=aarch64 bash $S verify "$T/exes.txt" >/dev/null 2>&1 && ko "verify: un solo ejecutable de otra arquitectura (mezcla) debe fallar" || ok "verify: mezcla de arquitecturas -> rc != 0"
elf "$T/crates/b/b-1" 3e
T11_HOST_ARCH=arm64 bash $S verify "$T/exes.txt" >/dev/null 2>&1 && ko "verify: arm64 (alias de uname en macOS) tratado como aarch64" || ok "verify: alias arm64 -> aarch64"
T11_HOST_ARCH=riscv64 bash $S verify "$T/exes.txt" >/dev/null 2>&1 && ko "verify: arquitectura desconocida debe fallar cerrado" || ok "verify: arquitectura desconocida -> rc != 0"
printf '#!/bin/sh\n' > "$T/crates/b/b-1"; chmod +x "$T/crates/b/b-1"
T11_HOST_ARCH=x86_64 bash $S verify "$T/exes.txt" >/dev/null 2>&1 && ko "verify: un no-ELF debe fallar" || ok "verify: no-ELF -> rc != 0"
elf "$T/crates/b/b-1" 3e; rm "$T/crates/b/b-1"
T11_HOST_ARCH=x86_64 bash $S verify "$T/exes.txt" >/dev/null 2>&1 && ko "verify: ejecutable ausente debe fallar" || ok "verify: ejecutable ausente -> rc != 0"
: > "$T/empty.txt"
T11_HOST_ARCH=x86_64 bash $S verify "$T/empty.txt" >/dev/null 2>&1 && ko "verify: lista vacia debe fallar" || ok "verify: lista vacia -> rc != 0"
T11_HOST_ARCH=x86_64 bash $S verify "$T/no-existe.txt" >/dev/null 2>&1 && ko "verify: sin lista debe fallar" || ok "verify: sin lista -> rc != 0"

# --- run-target / run-exact: sustituyen a `cargo test` (que recompilaria) con el ejecutable del artefacto ---
mk() { # mk <ruta> <salida de --list> <salida de --list --ignored> <resumen al ejecutar>
  cat > "$1" <<SH
#!/usr/bin/env bash
case "\$*" in
  *"--list"*"--ignored"*) printf '%s' '$3' ;;
  *"--list"*) printf '%s' '$2' ;;
  *) echo "running"; echo 'test result: $4. 1 passed; 0 failed' ;;
esac
SH
  chmod +x "$1"; }
mkdir -p "$T/crates/aios-cas" "$T/crates/aios-core"
mk "$T/crates/aios-cas/bundle_parts_race-0abc" $'race: test\n' '' ok
mk "$T/crates/aios-cas/cas_local-0def" $'x: test\n' '' ok
mk "$T/crates/aios-core/aios_core-0123" $'other: test\n' $'import_extractor::tests::memory::big: test\n' ok
mk "$T/crates/aios-core/engine-0456" $'e: test\n' '' ok
{ for e in aios-cas/bundle_parts_race-0abc aios-cas/cas_local-0def aios-core/aios_core-0123 aios-core/engine-0456; do echo "$T/crates/${e%/*}/Cargo.toml $T/crates/$e"; done; } > "$T/ex2.txt"
bash $S run-target "$T/ex2.txt" aios-cas bundle_parts_race >/dev/null 2>&1 && ok "run-target: ejecuta el objetivo por nombre y exige '1 passed'" || ko "run-target: caso feliz"
bash $S run-target "$T/ex2.txt" aios-cas no_existe >/dev/null 2>&1 && ko "run-target: objetivo ausente debe fallar" || ok "run-target: objetivo ausente -> rc != 0 (no 0 pruebas en silencio)"
bash $S run-target "$T/ex2.txt" aios-core bundle_parts_race >/dev/null 2>&1 && ko "run-target: crate equivocado debe fallar" || ok "run-target: respeta el crate"
mk "$T/crates/aios-cas/bundle_parts_race-0abc" $'race: test\nrace2: test\n' '' ok
sed -i.bak "s/1 passed/2 passed/" "$T/crates/aios-cas/bundle_parts_race-0abc"
bash $S run-target "$T/ex2.txt" aios-cas bundle_parts_race >/dev/null 2>&1 && ko "run-target: 2 pruebas en vez de exactamente 1 debe fallar" || ok "run-target: exige exactamente 1 passed"
mk "$T/crates/aios-cas/bundle_parts_race-0abc" $'race: test\n' '' FAILED
bash $S run-target "$T/ex2.txt" aios-cas bundle_parts_race >/dev/null 2>&1 && ko "run-target: 'FAILED' debe fallar" || ok "run-target: resultado no ok -> rc != 0"
cat > "$T/crates/aios-cas/bundle_parts_race-0abc" <<'SH'
#!/usr/bin/env bash
case "$*" in *--list*) echo 'race: test';; *) echo "test result: ok. 1 passed; 0 failed"; exit 101;; esac
SH
bash $S run-target "$T/ex2.txt" aios-cas bundle_parts_race >/dev/null 2>&1 && ko "run-target: rc != 0 del ejecutable con resumen ok debe fallar" || ok "run-target: propaga el rc del ejecutable"
bash $S run-exact "$T/ex2.txt" aios-core import_extractor::tests::memory::big --ignored >/dev/null 2>&1 && ok "run-exact --ignored: localiza el ejecutable que lista la prueba ignorada" || ko "run-exact: caso feliz"
bash $S run-exact "$T/ex2.txt" aios-core import_extractor::tests::memory::big >/dev/null 2>&1 && ko "run-exact: sin --ignored la prueba ignorada no existe y debe fallar" || ok "run-exact: una ignorada no se encuentra sin --ignored"
bash $S run-exact "$T/ex2.txt" aios-core nada --ignored >/dev/null 2>&1 && ko "run-exact: prueba ausente debe fallar" || ok "run-exact: prueba ausente -> rc != 0"
mk "$T/crates/aios-core/engine-0456" $'e: test\n' $'import_extractor::tests::memory::big: test\n' ok
bash $S run-exact "$T/ex2.txt" aios-core import_extractor::tests::memory::big --ignored >/dev/null 2>&1 && ko "run-exact: prueba en 2 ejecutables (ambigua) debe fallar" || ok "run-exact: coincidencia ambigua -> rc != 0"
bash $S wat >/dev/null 2>&1; [ $? -eq 2 ] && ok "uso incorrecto -> rc 2" || ko "uso incorrecto -> rc 2"
# --- ronda 5 (NB-3/NB-4/NB-9) ---
# NB-9: la ultima linea de la lista sin salto de linea tambien cuenta (read sin \n devuelve false pero rellena las variables)
printf '%s %s' "$T/crates/a/Cargo.toml" "$T/crates/a/a-1" > "$T/nonl.txt"
T11_HOST_ARCH=x86_64 bash $S verify "$T/nonl.txt" >/dev/null 2>&1 && ok "verify: ultima linea sin salto de linea se verifica" || ko "verify: ultima linea sin salto"
elf "$T/crates/a/a-1" b7
T11_HOST_ARCH=x86_64 bash $S verify "$T/nonl.txt" >/dev/null 2>&1 && ko "verify: ultima linea sin salto de otra arquitectura debe fallar" || ok "verify: ultima linea sin salto de otra arquitectura -> rc != 0"
elf "$T/crates/a/a-1" 3e
# NB-3: ante un fallo se vuelca la salida COMPLETA (como el original), no solo las ultimas 8 lineas
mkdir -p "$T/crates/aios-full"
cat > "$T/crates/aios-full/full_target-0aaa" <<'SH'
#!/usr/bin/env bash
case "$*" in *--list*) echo 'x: test';; *) for i in $(seq 1 30); do echo "linea-$i"; done; echo 'test result: FAILED. 0 passed; 1 failed'; exit 101;; esac
SH
chmod +x "$T/crates/aios-full/full_target-0aaa"
printf '%s %s\n' "$T/crates/aios-full/Cargo.toml" "$T/crates/aios-full/full_target-0aaa" > "$T/exfull.txt"
o=$(bash $S run-target "$T/exfull.txt" aios-full full_target 2>&1); echo "$o" | grep -q "^linea-1$" && echo "$o" | grep -q "^linea-30$" && ok "run_one: en fallo vuelca la salida completa (linea 1 y 30)" || ko "run_one: salida completa en fallo"
# NB-4 (a): dos ejecutables que casan con el objetivo -> rojo (no se elige uno)
mkdir -p "$T/crates/aios-dup"
mk "$T/crates/aios-dup/dup_t-0001" $'a: test\n' '' ok; mk "$T/crates/aios-dup/dup_t-0002" $'a: test\n' '' ok
{ echo "$T/crates/aios-dup/Cargo.toml $T/crates/aios-dup/dup_t-0001"; echo "$T/crates/aios-dup/Cargo.toml $T/crates/aios-dup/dup_t-0002"; } > "$T/exdup.txt"
bash $S run-target "$T/exdup.txt" aios-dup dup_t >/dev/null 2>&1 && ko "run-target: >1 ejecutable para el objetivo debe fallar" || ok "run-target: >1 ejecutable -> rc != 0"
# NB-4 (d): prefijo laxo -- `bundle_parts_race_v2-...` NO es el objetivo `bundle_parts_race`
mkdir -p "$T/crates/aios-pre"
mk "$T/crates/aios-pre/bundle_parts_race_v2-0abc" $'a: test\n' '' ok
printf '%s %s\n' "$T/crates/aios-pre/Cargo.toml" "$T/crates/aios-pre/bundle_parts_race_v2-0abc" > "$T/expre.txt"
bash $S run-target "$T/expre.txt" aios-pre bundle_parts_race >/dev/null 2>&1 && ko "run-target: un objetivo con prefijo comun no es el objetivo" || ok "run-target: prefijo laxo rechazado (se exige '<objetivo>-')"
# NB-4 (b): sin --exact el doble falla -> run-exact debe pasarlo siempre
mkdir -p "$T/crates/aios-ex"
cat > "$T/crates/aios-ex/ex_t-0abc" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *--list*) echo 'mod::una: test';;
  *--exact*) echo 'test result: ok. 1 passed; 0 failed';;
  *) echo 'test result: ok. 14 passed; 0 failed';;   # sin --exact cargo ejecutaria todas las que contengan el filtro
esac
SH
chmod +x "$T/crates/aios-ex/ex_t-0abc"
printf '%s %s\n' "$T/crates/aios-ex/Cargo.toml" "$T/crates/aios-ex/ex_t-0abc" > "$T/exex.txt"
bash $S run-exact "$T/exex.txt" aios-ex mod::una >/dev/null 2>&1 && ok "run-exact: pasa --exact (sin el el doble devuelve 14 passed y falla)" || ko "run-exact: sin --exact"
# NB-4 (c): el nombre se compara ENTERO (grep -x): `una` no es `mod::una` ni `xuna`
bash $S run-exact "$T/exex.txt" aios-ex una >/dev/null 2>&1 && ko "run-exact: un sufijo del nombre no es la prueba" || ok "run-exact: nombre parcial (sufijo) -> rc != 0"
mk "$T/crates/aios-ex/ex_t-0abc" $'xuna: test\n' '' ok
bash $S run-exact "$T/exex.txt" aios-ex una >/dev/null 2>&1 && ko "run-exact: 'xuna' no es 'una'" || ok "run-exact: grep de linea completa (-x)"
mk "$T/crates/aios-ex/ex_t-0abc" $'una: test\nunamas: test\n' '' ok
bash $S run-exact "$T/exex.txt" aios-ex una >/dev/null 2>&1 && ok "run-exact: 'una' y 'unamas' conviven; se elige la exacta" || ko "run-exact: nombre que es prefijo de otro"
# NB-9: el lector de test-parallel.sh (--exes-file) tampoco descarta la ultima linea sin salto
grep -qE 'while read -r manifest exe \|\| \[ -n "\$\{manifest:-\}" \]; do' scripts/dev/test-parallel.sh && ok "test-parallel.sh: el bucle de --exes-file lee la ultima linea sin salto" || ko "test-parallel.sh: ultima linea sin salto"
exit $fail
