#!/usr/bin/env bash
# Pruebas de scripts/ci/ci-local-lib.sh y scripts/ci/verify-bins-tar.py: cleanup verificado por etiqueta, volumenes en uso,
# verificacion del tar de binarios (rutas, enlaces, tipos, sha256). Con podman FALSO y tars sinteticos; sin red ni podman real.
# EXIT 0 = todo verde. Uso: bash scripts/ci/test-ci-local-lib.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
LIB=scripts/ci/ci-local-lib.sh
fail=0
ok() { echo "ok   - $1"; }
ko() { echo "FAIL - $1"; fail=1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/cll.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/st"

# podman FALSO: estado en $FAKE_STATE; FAKE_LS_RC, FAKE_RM_RC, FAKE_PS_RC, FAKE_VOLRM_RC fuerzan fallos; FAKE_LS_FAIL_2ND=1 hace
# fallar solo la segunda listada de pods (la verificacion posterior al borrado).
cat > "$T/bin/podman" <<'PM'
#!/usr/bin/env bash
S=$FAKE_STATE
echo "$*" >> "$S/calls.log"
case "$1 $2" in
  "pod ls")
    n=$(( $(cat "$S/lscount" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$S/lscount"
    if [ "${FAKE_LS_RC:-0}" != 0 ]; then echo "Error: cannot connect to podman" >&2; exit "$FAKE_LS_RC"; fi
    if [ "${FAKE_LS_FAIL_2ND:-0}" = 1 ] && [ "$n" -ge 2 ]; then echo "Error: lost connection" >&2; exit 1; fi
    cat "$S/pods" 2>/dev/null; exit 0 ;;
  "pod rm")
    if [ "${FAKE_RM_RC:-0}" != 0 ]; then echo "Error: pod is busy" >&2; exit "$FAKE_RM_RC"; fi
    name=${*: -1}; grep -vx "$name" "$S/pods" > "$S/pods.tmp" 2>/dev/null; mv "$S/pods.tmp" "$S/pods"; exit 0 ;;
  "ps -a")
    v=""; for a in "$@"; do case $a in volume=*) v=${a#volume=} ;; esac; done
    [ "${FAKE_PS_RC:-0}" = 0 ] || { echo "Error: cannot connect" >&2; exit "$FAKE_PS_RC"; }
    cat "$S/mounted-$v" 2>/dev/null; exit 0 ;;
  "volume rm")
    [ "${FAKE_VOLRM_RC:-0}" = 0 ] || { echo "Error: volume busy" >&2; exit "$FAKE_VOLRM_RC"; }
    rm -f "$S/vol-$3"; exit 0 ;;
  "volume exists") [ -f "$S/vol-$3" ]; exit $? ;;
  "volume inspect")
    [ -f "$S/vol-$3" ] || { echo "Error: no such volume" >&2; exit 1; }
    cat "$S/vol-$3"; exit 0 ;;
esac
exit 0
PM
chmod +x "$T/bin/podman"
export PATH="$T/bin:$PATH" FAKE_STATE="$T/st"
reset() { rm -rf "$T/st"; mkdir -p "$T/st"; }
calls() { grep -c "$1" "$T/st/calls.log" 2>/dev/null || true; }

# shellcheck disable=SC1090
. "$LIB" || { echo "FAIL - no se puede cargar $LIB"; exit 1; }

# --- cleanup de pods: solo verde si ls y rm funcionan y se verifica que ya no existen ----------------------------------------
reset; printf 'ci-local-R1-s1\nci-local-R1-s2\n' > "$T/st/pods"
out=$(FAKE_LS_RC=73 ci_local_remove_run R1 ci-local.owner=ci-local.sh 2>&1); rc=$?
[ "$rc" != 0 ] && [ "$(calls 'pod rm')" = 0 ] && ok "cleanup: pod ls falla (rc 73) -> error, no intenta borrar" || ko "cleanup: ls rc73 (rc=$rc calls=$(calls 'pod rm'): $out)"
echo "$out" | grep -qi 'borrad' && ko "cleanup: no debe anunciar borrado tras ls fallido" || ok "cleanup: ls fallido no anuncia borrado"

reset; printf 'ci-local-R1-s1\n' > "$T/st/pods"
out=$(FAKE_RM_RC=1 ci_local_remove_run R1 ci-local.owner=ci-local.sh 2>&1); rc=$?
[ "$rc" != 0 ] && grep -qx 'ci-local-R1-s1' "$T/st/pods" && ok "cleanup: pod rm falla -> rc != 0 y el pod sigue listado" || ko "cleanup: rm fallido (rc=$rc: $out)"

reset; printf 'ci-local-R1-s1\nci-local-R1-s2\n' > "$T/st/pods"
out=$(FAKE_LS_FAIL_2ND=1 ci_local_remove_run R1 ci-local.owner=ci-local.sh 2>&1); rc=$?
[ "$rc" != 0 ] && ok "cleanup: la verificacion posterior (ls) falla -> rc != 0, no declara exito" || ko "cleanup: verificacion ls fallida (rc=$rc: $out)"

reset; printf 'ci-local-R1-s1\nci-local-R1-s2\n' > "$T/st/pods"
out=$(ci_local_remove_run R1 ci-local.owner=ci-local.sh 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -s "$T/st/pods" ] && ok "cleanup: exito -> rc 0 y ningun pod de la ejecucion queda" || ko "cleanup: exito (rc=$rc: $out)"

reset; : > "$T/st/pods"
ci_local_remove_run R9 ci-local.owner=ci-local.sh >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "cleanup: sin pods de la ejecucion -> rc 0" || ko "cleanup: sin pods rc=$rc"

# La salida de --cleanup del script principal refleja el mismo resultado (cableado de ci-local.sh).
reset; printf 'ci-local-R2-s1\n' > "$T/st/pods"
out=$(FAKE_LS_RC=73 CI_LOCAL_RUN_ID_OVERRIDE=R2 bash scripts/ci/ci-local.sh --cleanup 2>&1); rc=$?
[ "$rc" != 0 ] && ! echo "$out" | grep -qi 'borrados' && ok "ci-local.sh --cleanup: podman caido -> rc != 0, sin 'borrados'" || ko "ci-local.sh --cleanup podman caido (rc=$rc: $out)"
reset; printf 'ci-local-R2-s1\n' > "$T/st/pods"
out=$(FAKE_RM_RC=1 CI_LOCAL_RUN_ID_OVERRIDE=R2 bash scripts/ci/ci-local.sh --cleanup 2>&1); rc=$?
[ "$rc" != 0 ] && ok "ci-local.sh --cleanup: rm fallido -> rc != 0" || ko "ci-local.sh --cleanup rm fallido (rc=$rc: $out)"

# --- volumenes: solo se borran si los creo este script y ningun contenedor (parado o no) los monta -------------------------
reset; echo ci-local.sh > "$T/st/vol-vA"; echo "ci-local-R3-build" > "$T/st/mounted-vA"
out=$(ci_local_remove_volume vA ci-local.sh 2>&1); rc=$?
[ "$rc" != 0 ] && [ "$(calls 'volume rm')" = 0 ] && [ -f "$T/st/vol-vA" ] && ok "volumen en uso por un contenedor -> no se borra, rc != 0" || ko "volumen en uso (rc=$rc: $out)"

reset; echo ci-local.sh > "$T/st/vol-vB"
out=$(ci_local_remove_volume vB ci-local.sh 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -f "$T/st/vol-vB" ] && ok "volumen propio libre -> se borra y rc 0 (verificado)" || ko "volumen libre (rc=$rc: $out)"

reset; echo otro-script > "$T/st/vol-vC"
out=$(ci_local_remove_volume vC ci-local.sh 2>&1); rc=$?
[ "$rc" != 0 ] && [ -f "$T/st/vol-vC" ] && [ "$(calls 'volume rm')" = 0 ] && ok "volumen sin etiqueta propia -> no se toca" || ko "volumen ajeno (rc=$rc: $out)"

reset; echo ci-local.sh > "$T/st/vol-vD"
out=$(FAKE_PS_RC=1 ci_local_remove_volume vD ci-local.sh 2>&1); rc=$?
[ "$rc" != 0 ] && [ -f "$T/st/vol-vD" ] && ok "podman ps falla -> no se puede comprobar uso: no se borra" || ko "ps fallido (rc=$rc: $out)"

reset; echo ci-local.sh > "$T/st/vol-vE"
out=$(FAKE_VOLRM_RC=1 ci_local_remove_volume vE ci-local.sh 2>&1); rc=$?
[ "$rc" != 0 ] && ok "volume rm falla -> rc != 0 (no anuncia borrado)" || ko "volume rm fallido (rc=$rc: $out)"

# --- verificacion del tar de binarios (sintetico, nunca extraido) -------------------------------------------------------------
mkdir -p "$T/tars"
python3 -I - "$T/tars" <<'PY'
import io, sys, tarfile, os, subprocess
d = sys.argv[1]
def mk(name, members):
    with tarfile.open(os.path.join(d, name), "w") as tf:
        for kind, nm, extra in members:
            ti = tarfile.TarInfo(nm)
            if kind == "file":
                ti.size = 1; tf.addfile(ti, io.BytesIO(b"x"))
            elif kind == "dir":
                ti.type = tarfile.DIRTYPE; ti.mode = 0o755; tf.addfile(ti)
            elif kind in ("sym", "lnk"):
                ti.type = tarfile.SYMTYPE if kind == "sym" else tarfile.LNKTYPE; ti.linkname = extra; tf.addfile(ti)
            elif kind == "chr":
                ti.type = tarfile.CHRTYPE; ti.devmajor = 1; ti.devminor = 3; tf.addfile(ti)
good = [("dir", "target/", None), ("dir", "target/debug/", None), ("file", "target/debug/aios-x", None),
        ("sym", "target/debug/alias", "aios-x"), ("sym", "target/debug/up", "../debug/aios-x"),
        ("lnk", "target/debug/hard", "target/debug/aios-x")]
mk("good.tar", good)
mk("abs.tar", [("file", "/tmp/pwned", None)])
mk("dotdot.tar", [("file", "../pwned", None)])
mk("dotdot-mid.tar", [("file", "target/../../pwned", None)])
mk("sym-abs.tar", [("sym", "target/x", "/etc/passwd")])
mk("sym-escape.tar", [("sym", "target/y", "../../../etc")])
mk("sym-dotdot.tar", [("sym", "target/z", "../..")])
mk("lnk-escape.tar", [("lnk", "target/h", "../../secret")])
mk("dev.tar", [("chr", "target/null", None)])
mk("sym-ok-then-abs.tar", [("sym", "target/a", "b"), ("file", "/etc/cron.d/evil", None)])
for n in ("good", "abs", "dotdot", "sym-escape"):
    subprocess.run(["zstd", "-q", "-f", os.path.join(d, n + ".tar"), "-o", os.path.join(d, n + ".tar.zst")], check=True)
PY
[ -f "$T/tars/good.tar.zst" ] || { echo "FAIL - no se generaron los tars sinteticos (zstd/python)"; exit 1; }
v() { python3 -I scripts/ci/verify-bins-tar.py "$@" >"$T/v.out" 2>&1; }

v "$T/tars/good.tar"; [ $? = 0 ] && ok "verify: tar limpio (dirs, fichero, enlaces relativos internos) -> acepta" || ko "verify: tar limpio rechazado ($(cat "$T/v.out"))"
v "$T/tars/good.tar.zst"; [ $? = 0 ] && ok "verify: tar.zst limpio -> acepta" || ko "verify: tar.zst limpio ($(cat "$T/v.out"))"
for n in abs dotdot dotdot-mid sym-abs sym-escape sym-dotdot lnk-escape dev sym-ok-then-abs; do
  v "$T/tars/$n.tar"; rc=$?
  [ "$rc" = 1 ] && ok "verify: $n.tar rechazado (rc 1)" || ko "verify: $n.tar debia rechazarse (rc=$rc)"
done
v "$T/tars/dotdot.tar.zst"; [ $? = 1 ] && ok "verify: tar.zst malicioso rechazado" || ko "verify: tar.zst malicioso aceptado"
[ ! -e /tmp/pwned ] && [ ! -e "$T/pwned" ] && ok "verify: no extrae nada (sin efectos en el disco)" || ko "verify: deja efectos en disco"

sum=$(shasum -a 256 "$T/tars/good.tar.zst" | cut -d' ' -f1)
v --sha256 "$sum" "$T/tars/good.tar.zst"; [ $? = 0 ] && ok "verify --sha256: hash correcto -> acepta" || ko "verify --sha256 correcto ($(cat "$T/v.out"))"
v --sha256 "$(printf '0%.0s' $(seq 1 64))" "$T/tars/good.tar.zst"; [ $? = 1 ] && ok "verify --sha256: hash distinto -> rechaza" || ko "verify --sha256 distinto"
v --sha256 "nohex" "$T/tars/good.tar.zst"; [ $? = 2 ] && ok "verify --sha256: formato invalido -> rc 2" || ko "verify --sha256 formato"
ci_local_verify_bins "$T/tars/good.tar.zst" "$sum" >/dev/null 2>&1 && ok "lib: ci_local_verify_bins con hash correcto -> rc 0" || ko "lib: ci_local_verify_bins"
ci_local_verify_bins "$T/tars/abs.tar" "" >/dev/null 2>&1; [ $? != 0 ] && ok "lib: ci_local_verify_bins rechaza tar malicioso" || ko "lib: ci_local_verify_bins acepta malicioso"

exit $fail
