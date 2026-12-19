#!/usr/bin/env python3
"""Ejecuta los pasos `run:` de un job de .github/workflows/ci.yml tal cual (oraculo local de CI, scripts/ci/ci-local.sh).

No duplica logica del workflow: lee el YAML y ejecuta, en orden, cada paso con `run:` de ese job con la misma semantica que el
runner de GitHub (shell `bash --noprofile --norc -eo pipefail`, `env:` de workflow/job/paso, `working-directory`, `if:`
always()/failure()/success(), `continue-on-error`, GITHUB_ENV/GITHUB_OUTPUT/GITHUB_STEP_SUMMARY y expresiones `${{ ... }}`).
Los pasos `uses:` (checkout, cache, upload/download-artifact) no se ejecutan: ci-local.sh hace su equivalente fuera.

Uso:
  ci-local-steps.py run --job J [--matrix k=v ...] [--skip "nombre"] [--only-step "nombre"]
  ci-local-steps.py matrix --job J --key shard      # imprime los valores de la matriz, uno por linea
  ci-local-steps.py service --job J --name postgres # imprime image=..., env.K=V resueltos del servicio
Entorno: GITHUB_WORKSPACE, RUNNER_TEMP (obligatorios en `run`); CI_LOCAL_RUN_ID, CI_LOCAL_RUN_ATTEMPT, CI_LOCAL_SHA (opcionales).
"""
import argparse
import os
import re
import subprocess
import sys

import yaml

WORKFLOW = os.environ.get("CI_LOCAL_WORKFLOW", ".github/workflows/ci.yml")
EXPR = re.compile(r"\$\{\{\s*(.*?)\s*\}\}")


def load(job):
    with open(WORKFLOW) as f:
        wf = yaml.safe_load(f)
    return wf, wf["jobs"][job]


def make_ctx(wf, job, matrix, steps_out):
    run_id = os.environ.get("CI_LOCAL_RUN_ID", "9000000001")
    return {
        "github": {
            "run_id": run_id,
            "run_attempt": os.environ.get("CI_LOCAL_RUN_ATTEMPT", "1"),
            "sha": os.environ.get("CI_LOCAL_SHA", "0" * 40),
            "workspace": os.environ.get("GITHUB_WORKSPACE", ""),
            "event_name": "pull_request",
        },
        "runner": {"temp": os.environ.get("RUNNER_TEMP", "")},
        "matrix": matrix,
        "env": {},
        "steps": steps_out,
        "job": {"status": "success"},
        "secrets": {},
    }


def lookup(ctx, path):
    cur = ctx
    for part in path.split("."):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        else:
            # Como en GitHub: un secret ausente o los outputs de un paso sin outputs (uses:, id inexistente) son cadena vacia.
            if path.startswith(("secrets.", "steps.")):
                return ""
            raise KeyError(f"expresion no soportada o contexto ausente: ${{{{ {path} }}}}")
    return cur


def subst(text, ctx):
    if not isinstance(text, str):
        return text
    return EXPR.sub(lambda m: str(lookup(ctx, m.group(1))), text)


def parse_env_file(path):
    out = {}
    if not os.path.exists(path):
        return out
    with open(path) as f:
        lines = f.read().splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)<<(\S+)$", line)
        if m:
            key, delim, buf = m.group(1), m.group(2), []
            i += 1
            while i < len(lines) and lines[i] != delim:
                buf.append(lines[i])
                i += 1
            out[key] = "\n".join(buf)
        elif "=" in line:
            k, v = line.split("=", 1)
            out[k] = v
        i += 1
    return out


def cmd_matrix(args):
    _, job = load(args.job)
    for v in job["strategy"]["matrix"][args.key]:
        print(v)


def cmd_service(args):
    wf, job = load(args.job)
    ctx = make_ctx(wf, args.job, {}, {})
    svc = job["services"][args.name]
    print("image=" + subst(svc["image"], ctx))
    for k, v in (svc.get("env") or {}).items():
        print(f"env.{k}={subst(str(v), ctx)}")


def cmd_run(args):
    wf, job = load(args.job)
    matrix = dict(kv.split("=", 1) for kv in args.matrix)
    steps_out = {}
    ctx = make_ctx(wf, args.job, matrix, steps_out)
    env = dict(os.environ)
    base_env = {}
    for src in (wf.get("env") or {}, job.get("env") or {}):
        for k, v in src.items():
            base_env[k] = subst(str(v), ctx)
    env.update(base_env)
    ctx["env"] = dict(base_env)
    tmp = os.environ["RUNNER_TEMP"]
    gh_env, gh_out, gh_sum = (os.path.join(tmp, n) for n in ("github_env", "github_output", "github_step_summary"))
    for p in (gh_env, gh_out, gh_sum):
        open(p, "a").close()
    env.update(GITHUB_ENV=gh_env, GITHUB_OUTPUT=gh_out, GITHUB_STEP_SUMMARY=gh_sum, GITHUB_ACTIONS="true", CI="true",
               GITHUB_RUN_ID=ctx["github"]["run_id"], GITHUB_SHA=ctx["github"]["sha"])
    failed = False
    rc_final = 0
    for idx, step in enumerate(job["steps"], 1):
        name = step.get("name") or step.get("id") or f"step {idx}"
        if args.only_step and name != args.only_step:
            continue
        if "uses" in step:
            print(f"--- [{idx}] {name}: SALTADO (uses: {step['uses'].split('@')[0]}; lo cubre ci-local.sh)", flush=True)
            if step.get("id"):
                steps_out[step["id"]] = {"outputs": {}}
            continue
        if name in args.skip:
            print(f"--- [{idx}] {name}: SALTADO (especifico del runner de GitHub)", flush=True)
            continue
        cond = str(step.get("if", "success()")).strip()
        ctx["job"]["status"] = "failure" if failed else "success"
        if cond in ("always()", "${{ always() }}"):
            go = True
        elif cond in ("failure()", "${{ failure() }}"):
            go = failed
        elif cond in ("success()", "${{ success() }}"):
            go = not failed
        else:
            raise SystemExit(f"condicion if no soportada: {cond!r} en el paso {name!r}")
        if not go:
            print(f"--- [{idx}] {name}: omitido por if: {cond}", flush=True)
            continue
        # Aislamiento: GITHUB_OUTPUT es por paso (como en el runner); lo escrito por un paso no se filtra al siguiente.
        open(gh_out, "w").close()
        senv = dict(env)
        sctx_env = dict(ctx["env"])
        for k, v in (step.get("env") or {}).items():
            senv[k] = subst(str(v), {**ctx, "env": sctx_env})
        script = subst(step["run"], {**ctx, "env": sctx_env})
        extra = os.environ.get("CI_LOCAL_TEST_PARALLEL_EXTRA", "")
        if extra:  # p. ej. "--only <prueba>": se anade a las llamadas de test-parallel.sh (unica desviacion del paso)
            script = script.replace("scripts/dev/test-parallel.sh ", "scripts/dev/test-parallel.sh " + extra + " ")
        wd = step.get("working-directory")
        cwd = os.path.join(os.environ["GITHUB_WORKSPACE"], subst(wd, ctx)) if wd else os.environ["GITHUB_WORKSPACE"]
        print(f"=== [{idx}] {name}", flush=True)
        t0 = os.times()[4]
        p = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script], cwd=cwd, env=senv)
        dt = os.times()[4] - t0
        # GITHUB_ENV y GITHUB_OUTPUT de ESTE paso valen para los siguientes (como en el runner).
        for k, v in parse_env_file(gh_env).items():
            env[k] = v
            ctx["env"][k] = v
        if step.get("id"):
            steps_out[step["id"]] = {"outputs": parse_env_file(gh_out)}
        ok = p.returncode == 0
        print(f"=== [{idx}] {name}: {'ok' if ok else 'FALLO rc=' + str(p.returncode)} ({dt:.0f}s)", flush=True)
        if not ok and not step.get("continue-on-error"):
            failed = True
            rc_final = rc_final or p.returncode
    sys.exit(rc_final)


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--job", required=True)
    r.add_argument("--matrix", action="append", default=[])
    r.add_argument("--skip", action="append", default=[])
    r.add_argument("--only-step")
    m = sub.add_parser("matrix")
    m.add_argument("--job", required=True)
    m.add_argument("--key", required=True)
    s = sub.add_parser("service")
    s.add_argument("--job", required=True)
    s.add_argument("--name", required=True)
    a = ap.parse_args()
    {"run": cmd_run, "matrix": cmd_matrix, "service": cmd_service}[a.cmd](a)


if __name__ == "__main__":
    main()
