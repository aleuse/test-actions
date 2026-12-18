#!/usr/bin/env python3
"""D-14 · informe de las corridas pareadas x64/arm64 sobre el MISMO SHA (solo stdlib; sin red; función pura sobre un JSON).

Entrada (--runs runs.json): lista de {"run_id", "arch": "x64"|"arm64", "rep": int, "head_sha", "jobs": [{"name", "conclusion",
"started_at", "completed_at", "labels": [..]}]}; la produce `arm-paired-run.sh collect`.
Criterios del plan (V3 §D-14): K >= 10 corridas por arquitectura sobre el mismo SHA; duración arm <= 1,2x; 0 diferencias de veredicto.
- Duración: por job (mediana arm / mediana x64) y agregada (suma de medianas de los jobs que de verdad se movieron a arm, es decir,
  los que en las corridas arm64 tuvieron una etiqueta de runner *-arm). Los jobs que corren en x64 en ambos lados no cuentan.
- Veredicto por job y arquitectura: el conjunto de conclusiones de las K corridas. Iguales y de un solo valor = sin diferencia.
  Distintos y de un solo valor en cada lado = DIFERENCIA DE ARQUITECTURA (cuenta). Si algún lado no es uniforme (el mismo job a veces
  verde, a veces rojo en la MISMA arquitectura) = inestable: no se atribuye a la arquitectura, pero el veredicto global queda INDETERMINADO.
- Un job que aparece solo en una arquitectura (menos corridas) = DIFERENCIA («ausente»).
- USD: minutos facturables (techo por job a minuto) por corrida x tarifa (x64 0,006; arm 0,005) sobre los jobs movidos [E: la tarifa de
  los jobs movidos se confirma solo con la facturación real].
Salida: markdown en stdout (y --json out.json). Código: 0 cumple; 1 no cumple; 3 indeterminado/insuficiente (K<10, SHA distintos, inestables).
"""
import argparse, json, math, statistics, sys
from collections import defaultdict
from datetime import datetime

RATE = {"x64": 0.006, "arm64": 0.005}


def secs(j):
    try:
        a = datetime.fromisoformat(j["started_at"].replace("Z", "+00:00"))
        b = datetime.fromisoformat(j["completed_at"].replace("Z", "+00:00"))
        return max((b - a).total_seconds(), 0.0)
    except Exception:
        return None


def is_arm_label(labels):
    return any("arm" in (l or "").lower() for l in labels or [])


def analyse(runs, k_min=10, max_ratio=1.2, ignore=()):
    by_arch = defaultdict(list)
    for r in runs:
        by_arch[r["arch"]].append(r)
    problems = []  # (texto, severidad) severidad: "fail" | "indet"
    shas = {r.get("head_sha") for r in runs}
    if len(shas) != 1 or None in shas:
        problems.append((f"las corridas no son del mismo SHA ({sorted(map(str, shas))})", "indet"))
    for arch in ("x64", "arm64"):
        n = len(by_arch.get(arch, []))
        if n < k_min:
            problems.append((f"{arch}: {n} corridas (< K={k_min})", "indet"))
    # job -> arch -> [(conclusion, secs, labels)]
    jobs = defaultdict(lambda: defaultdict(list))
    for r in runs:
        for j in r["jobs"]:
            if any(j["name"].startswith(p) for p in ignore):
                continue
            jobs[j["name"]][r["arch"]].append((j.get("conclusion"), secs(j), j.get("labels") or []))
    rows, arch_diffs, unstable, moved_x, moved_a = [], [], [], 0.0, 0.0
    usd = {"x64": 0.0, "arm64": 0.0}
    for name in sorted(jobs):
        d = jobs[name]
        kx, ka = len(d.get("x64", [])), len(d.get("arm64", []))
        cx = {c for c, _, _ in d.get("x64", [])}
        ca = {c for c, _, _ in d.get("arm64", [])}
        moved = any(is_arm_label(l) for _, _, l in d.get("arm64", [])) and not any(is_arm_label(l) for _, _, l in d.get("x64", []))
        verdict = "igual"
        if kx != ka or not kx or not ka:
            verdict = "AUSENTE"; arch_diffs.append(f"{name}: x64 en {kx} corridas, arm64 en {ka}")
        elif len(cx) > 1 or len(ca) > 1:
            verdict = "inestable"; unstable.append(f"{name}: x64 {sorted(map(str, cx))}, arm64 {sorted(map(str, ca))}")
        elif cx != ca:
            verdict = "DIFERENCIA"; arch_diffs.append(f"{name}: x64 {sorted(map(str, cx))} vs arm64 {sorted(map(str, ca))}")
        tx = [s for _, s, _ in d.get("x64", []) if s is not None]
        ta = [s for _, s, _ in d.get("arm64", []) if s is not None]
        mx = statistics.median(tx) if tx else None
        ma = statistics.median(ta) if ta else None
        ratio = (ma / mx) if (mx and ma) else None
        if moved and mx and ma:
            moved_x += mx; moved_a += ma
            usd["x64"] += sum(math.ceil(s / 60) for s in tx) / max(len(tx), 1) * RATE["x64"]
            usd["arm64"] += sum(math.ceil(s / 60) for s in ta) / max(len(ta), 1) * RATE["arm64"]
        rows.append((name, moved, mx, ma, ratio, verdict))
    agg = (moved_a / moved_x) if moved_x else None
    over = [f"{n}: {r:.2f}x" for n, mv, _, _, r, _ in rows if mv and r and r > max_ratio]
    if agg is None:
        problems.append(("ningún job se movió a arm (¿CI_ARM/runner_arch no aplicó?)", "indet"))
    elif agg > max_ratio:
        problems.append((f"duración agregada arm/x64 = {agg:.2f}x (> {max_ratio}x)", "fail"))
    for t in arch_diffs:
        problems.append(("veredicto: " + t, "fail"))
    for t in unstable:
        problems.append(("inestable (no atribuible a la arquitectura): " + t, "indet"))
    status = "CUMPLE"
    if any(s == "fail" for _, s in problems):
        status = "NO CUMPLE"
    elif problems:
        status = "INDETERMINADO"
    return {"status": status, "agg_ratio": agg, "rows": rows, "problems": problems, "over": over, "usd_per_run": usd,
            "k": {a: len(v) for a, v in by_arch.items()}}


def render(res, max_ratio):
    f = lambda v: "-" if v is None else f"{v:.0f}"
    o = [f"## D-14 · corridas pareadas x64/arm64: {res['status']}", "",
         f"Corridas por arquitectura: {res['k']}. Criterios: arm <= {max_ratio}x (agregado), 0 diferencias de veredicto, K >= 10, mismo SHA.", "",
         "| job | movido | x64 mediana s | arm64 mediana s | arm/x64 | veredicto |", "|---|---|---|---|---|---|"]
    for n, mv, mx, ma, r, v in res["rows"]:
        o.append(f"| {n} | {'sí' if mv else 'no'} | {f(mx)} | {f(ma)} | {'-' if r is None else f'{r:.2f}x'} | {v} |")
    agg = res["agg_ratio"]
    o += ["", f"Duración agregada de los jobs movidos (suma de medianas): {'-' if agg is None else f'{agg:.2f}x'}"]
    if res["over"]:
        o.append("Jobs individuales sobre el tope: " + "; ".join(res["over"]))
    u = res["usd_per_run"]
    if u["x64"]:
        o.append(f"USD por corrida de los jobs movidos [E, tarifas 0,006/0,005]: x64 {u['x64']:.3f} -> arm64 {u['arm64']:.3f} ({(1 - u['arm64'] / u['x64']) * 100:.1f} % menos)")
    if res["problems"]:
        o += ["", "Problemas:"] + [f"- {t}" for t, _ in res["problems"]]
    return "\n".join(o)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", required=True)
    ap.add_argument("--k-min", type=int, default=10)
    ap.add_argument("--max-ratio", type=float, default=1.2)
    ap.add_argument("--ignore", action="append", default=[], help="prefijo de nombre de job a ignorar (repetible)")
    ap.add_argument("--json")
    a = ap.parse_args(argv)
    res = analyse(json.load(open(a.runs)), a.k_min, a.max_ratio, tuple(a.ignore))
    print(render(res, a.max_ratio))
    if a.json:
        json.dump(res, open(a.json, "w"), indent=1, default=str)
    return {"CUMPLE": 0, "NO CUMPLE": 1}.get(res["status"], 3)


if __name__ == "__main__":
    sys.exit(main())
