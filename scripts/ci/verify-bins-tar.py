#!/usr/bin/env python3
"""Valida el tar de binarios de prueba (aios-test-bins.tar[.zst]) ANTES de extraerlo, sin extraer nada.

Rechaza (rc 1) si alguna entrada: tiene ruta absoluta o `..` ; es un enlace simbolico o duro cuyo destino es absoluto o sale
del directorio de extraccion ; es de un tipo distinto de fichero regular, directorio o enlace (dispositivos, fifos...).
Con --sha256 HEX comprueba el hash del archivo tal cual (el .zst comprimido). rc 2 = uso incorrecto.

Uso: python3 -I scripts/ci/verify-bins-tar.py [--sha256 HEX] FICHERO
"""
import argparse
import hashlib
import posixpath
import re
import subprocess
import sys
import tarfile


def fail(msg):
    print(f"verify-bins: RECHAZADO: {msg}", file=sys.stderr)
    sys.exit(1)


def name_problem(name):
    if name.startswith("/") or re.match(r"^[A-Za-z]:", name):
        return f"ruta absoluta: {name!r}"
    if "\\" in name or "\0" in name:
        return f"caracter no permitido en la ruta: {name!r}"
    if ".." in name.split("/"):
        return f"`..` en la ruta: {name!r}"
    return None


def link_problem(m):
    target = m.linkname
    if not target:
        return f"enlace sin destino: {m.name!r}"
    if target.startswith("/") or "\\" in target or "\0" in target:
        return f"enlace con destino absoluto o no permitido: {m.name!r} -> {target!r}"
    if m.issym():
        full = posixpath.normpath(posixpath.join(posixpath.dirname(m.name), target))
    else:  # enlace duro: el destino es una entrada del archivo, relativa a la raiz
        full = posixpath.normpath(target)
    if full == ".." or full.startswith("../") or full.startswith("/"):
        return f"enlace fuera del destino: {m.name!r} -> {target!r}"
    return None


def check_members(tf):
    count = 0
    for m in tf:
        count += 1
        p = name_problem(m.name)
        if p:
            fail(p)
        if m.issym() or m.islnk():
            p = link_problem(m)
            if p:
                fail(p)
        elif not (m.isreg() or m.isdir()):
            fail(f"tipo de entrada no permitido ({m.type!r}): {m.name!r}")
    if count == 0:
        fail("el archivo no tiene entradas")
    return count


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--sha256", default="")
    ap.add_argument("file")
    a = ap.parse_args()
    try:
        if a.sha256 and not re.fullmatch(r"[0-9a-f]{64}", a.sha256.lower()):
            print("verify-bins: --sha256 debe ser 64 hex", file=sys.stderr)
            sys.exit(2)
        if a.sha256 and sha256_of(a.file) != a.sha256.lower():
            fail(f"sha256 distinto del esperado para {a.file}")
        if a.file.endswith(".zst"):
            proc = subprocess.Popen(["zstd", "-dc", "--", a.file], stdout=subprocess.PIPE)
            with tarfile.open(fileobj=proc.stdout, mode="r|") as tf:
                n = check_members(tf)
            proc.stdout.close()
            rc = proc.wait()
            if rc != 0:
                fail(f"zstd no pudo descomprimir {a.file} (rc={rc})")
        else:
            with tarfile.open(a.file, mode="r|*") as tf:
                n = check_members(tf)
    except (tarfile.TarError, OSError) as e:
        fail(f"no es un tar valido o no se puede leer ({e})")
    print(f"verify-bins: OK ({n} entradas, sin rutas absolutas ni enlaces fuera del destino)")


if __name__ == "__main__":
    main()
