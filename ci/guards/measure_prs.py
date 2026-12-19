#!/usr/bin/env python3
"""T-12: % de PR mergeados que el ratchet habría bloqueado (solo lectura: git log/diff/show).

  python3 -I ci/guards/measure_prs.py [--n 40] [--ref origin/develop] [--repo .]
Toma los últimos N merges `Merge pull request #N` de la primera línea de --ref; por cada uno compara
merge-base(M^1, M^2)..M^2 con las guardas de rules.py. Imprime una línea CSV por PR y un resumen.
"""
import argparse
import io
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import engine  # noqa: E402
import rules  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--n", type=int, default=40)
    ap.add_argument("--ref", default=rules.DEFAULT_REF)
    ap.add_argument("--repo", default=".")
    a = ap.parse_args()
    repo = os.path.abspath(a.repo)
    out, _ = engine.git(repo, "log", "--merges", "--first-parent", "--format=%H %P|%s", a.ref)
    prs = []
    for line in out.splitlines():
        head, subj = line.split("|", 1)
        m = re.match(r"Merge pull request #(\d+)", subj)
        parts = head.split()
        if m and len(parts) == 3:
            prs.append((m.group(1), parts[1], parts[2]))
        if len(prs) >= a.n:
            break
    blocked = 0
    print("pr,bloqueado,avisos_warn,detalle")
    warned = 0
    for num, p1, p2 in prs:
        base, rc = engine.git(repo, "merge-base", p1, p2, ok_fail=True)
        if rc != 0:
            print("%s,?,0,sin merge-base" % num)
            continue
        buf = io.StringIO()
        rc = engine.check(repo, rules.GUARDS, rules.DEFAULT_REF, base.strip(), buf, head=p2)
        if rc:
            blocked += 1
        det = ";".join(l.split(":")[0].replace("GUARDA ", "") + "@" + l.split(" ")[3] if False else l.strip()
                       for l in buf.getvalue().splitlines() if l.startswith("GUARDA "))
        nwarn = sum(1 for l in buf.getvalue().splitlines() if l.startswith("AVISO GUARDA "))
        warned += 1 if nwarn else 0
        print('%s,%d,%d,"%s"' % (num, 1 if rc else 0, nwarn, det.replace('"', "'")))
    print("TOTAL prs=%d bloqueados=%d (%.1f %%) con_aviso_warn=%d" % (len(prs), blocked, 100.0 * blocked / max(1, len(prs)), warned))


if __name__ == "__main__":
    main()
