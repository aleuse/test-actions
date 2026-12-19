#!/usr/bin/env python3
"""Herramienta MANUAL (no corre en CI ni en el gate): contrasta el enmascarado de `engine.mask` con un ORÁCULO real.

  api  : `Ripper.lex` (el lexer de Ruby) -> oracle_ripper.ruby            (requiere `ruby`)
  front: el scanner/AST de `typescript`  -> oracle_ts.mjs            (requiere `node` y node_modules/typescript)

  python3 -I ci/guards/oracle/compare.py [--repo .] [--list]

Para cada archivo compara, línea a línea, el texto enmascarado con la vista «solo código» del oráculo y cuenta:
  - OCULTAS CON CLAVE (falso negativo): líneas donde el oráculo ve una palabra clave de las reglas (sleep, Time.now,
    waitForTimeout, vi.*, …) como CÓDIGO y el enmascarado la oculta. Debe ser 0: es lo que la guarda no puede permitirse.
  - código enmascarado (cualquiera) y texto que queda visible (falso positivo asumido): informativos.
Sale con 1 si hay líneas ocultas con clave. Escribe sus JSON temporales en $TMPDIR y los borra.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
import engine  # noqa: E402

KW = {
    "rb": re.compile(r"\bsleep\b|Time\.now|Date\.today|DateTime\.now|\bbefore\b|\bENV\b|use_transactional|truncation|"
                     r"DatabaseCleaner|Thread|\bfork\b|Timecop|travel_to|with_env|ensure|\bdef\b|\bdo\b|\bend\b"),
    "js": re.compile(r"waitForTimeout|setTimeout|vi\.\w+|mockReset|restoreAllMocks|resetAllMocks|\bdescribe\b|"
                     r"\bbeforeEach\b|\bafterEach\b|\bit\b|\btest\b|\bsetup\b"),
}


def list_files(repo, lang):
    out = subprocess.run(["git", "-C", repo, "ls-files", "-z"], stdout=subprocess.PIPE, check=True).stdout.decode()
    files = [f for f in out.split("\0") if f]
    if lang == "rb":
        return [f for f in files if f.startswith("spec/") and f.endswith(".rb")]
    return [f for f in files if re.search(r"\.(test|spec)\.tsx?$", f) and not f.startswith(("node_modules/", "ci/guards/"))]


def run_oracle(root, files, lang, ts_root=None):
    tmp = tempfile.mkdtemp(prefix="guards-oracle-")
    try:
        out = os.path.join(tmp, "oracle.json")
        cmd = (["ruby", os.path.join(HERE, "oracle_ripper.ruby"), root, out] if lang == "rb"
               else ["node", os.path.join(HERE, "oracle_ts.mjs"), ts_root or root, root, out])
        subprocess.run(cmd, input="\n".join(files).encode(), check=True)
        with open(out, encoding="utf-8") as f:
            return json.load(f)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def compare(root, files, lang, ts_root=None):
    oracle = run_oracle(root, files, lang, ts_root)
    kw = KW[lang]
    hidden, fp, lost_lines = {}, {}, {}
    for f, o in oracle.items():
        try:
            with open(os.path.join(root, f), encoding="utf-8") as fh:
                text = fh.read()
        except (OSError, UnicodeDecodeError):
            continue
        ml, ol, tl = engine.mask(text, lang).split("\n"), o.split("\n"), text.split("\n")
        if len(ml) != len(ol):
            continue
        for i, (a, b, c) in enumerate(zip(ml, ol, tl)):
            if a == b:
                continue
            ka = [x.group() for x in kw.finditer(a)]
            kb = [x.group() for x in kw.finditer(b)]
            if ka != kb:
                (hidden if len(ka) < len(kb) else fp).setdefault(f, []).append((i + 1, c.strip()[:110]))
            if len(a) == len(b) and any(a[k] == " " and b[k] != " " and c[k] != " " for k in range(len(a))):
                lost_lines.setdefault(f, []).append(i + 1)
    return {"hidden": hidden, "visible_text": fp, "masked_code": lost_lines}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=".")
    ap.add_argument("--lang", choices=["rb", "js"])
    a = ap.parse_args()
    repo = os.path.abspath(a.repo)
    lang = a.lang or ("rb" if os.path.exists(os.path.join(repo, "Gemfile")) else "js")
    files = list_files(repo, lang)
    r = compare(repo, files, lang)
    n = lambda d: sum(len(v) for v in d.values())
    print("archivos: %d" % len(files))
    print("OCULTAS CON CLAVE (falso negativo, debe ser 0): %d líneas en %d archivos" % (n(r["hidden"]), len(r["hidden"])))
    for f, v in list(r["hidden"].items())[:20]:
        for ln, t in v[:3]:
            print("   %s:%d  %s" % (f, ln, t))
    print("código enmascarado (cualquiera, informativo): %d líneas en %d archivos" % (n(r["masked_code"]), len(r["masked_code"])))
    print("texto que queda visible (falso positivo asumido, informativo): %d líneas en %d archivos" % (n(r["visible_text"]), len(r["visible_text"])))
    return 1 if r["hidden"] else 0


if __name__ == "__main__":
    sys.exit(main())
