#!/usr/bin/env python3
"""T-13 (os): drift check diario agents<->os<->gateway y `pin-bump` (PR borrador). Solo stdlib; habla con GitHub solo por `gh api` (GET).

  pin_drift.py drift --repo-root R --os-repo OWNER/REPO [--now ISO] [--json F] [--strict] [--max-lag-h 24] [--max-lag-commits 20]
      Informe de deriva. NO bloquea (rc 0) salvo --strict con una DISCREPANCIA (rc 1). rc 2: error de API o pines invalidos (falla cerrado:
      nunca declara «sin deriva» si no pudo leer algo).
  pin_drift.py bump  --repo-root R --os-repo OWNER/REPO [--now ISO] [--json F] [--apply] [--base develop]
      Plan para subir AIOS_AGENTS_SHA al head de agents develop. DRY-RUN por defecto (no escribe, no empuja, no abre nada).
      --apply solo con la variable CI_PIN_BUMP=on (si no, rc 4): rama agent/pin-bump-agents-<sha8>, commit solo de ci/pins.env, push SIN force,
      `gh pr create --draft`. Idempotente (si la rama o el PR existen no hace nada). rc 3: bloqueado por discrepancia.

Que mira (todo de lectura):
  - AIOS_AGENTS_SHA / AIOS_GATEWAY_SHA de ci/pins.env frente al head de develop de cada repo (commits y horas del commit mas viejo sin absorber).
  - Coherencia: ci/engine.env del bundle de agents EN EL PIN debe traer GATEWAY_SHA == AIOS_GATEWAY_SHA de os (lo dice ese fichero); si no, DISCREPANCIA.
  - Motor: ENGINE_SHA del bundle y AIOS_ENGINE_SHA del gateway frente al head de os (informativo).
El pin del GATEWAY nunca se bumpea solo: debe cuadrar con el Cargo.lock del motor (cargo --locked) y la intencion de ese pin no esta documentada.
"""
import argparse
import datetime as dt
import difflib
import json
import os
import re
import subprocess
import sys

AGENTS_REPO = "aleuse/test-actions"
GATEWAY_REPO = "aleuse/test-actions"
SHA = re.compile(r"^[0-9a-f]{40}$")
RAW = "Accept: application/vnd.github.raw+json"


class Fallo(Exception):
    def __init__(self, msg, rc=2):
        super().__init__(msg)
        self.rc = rc


def gh(args, raw=False, token_var=None):
    exe = os.environ.get("PIN_GH", "gh")
    cmd = [exe] + (["api", "-H", RAW] + args if raw else args)
    env = dict(os.environ)
    if token_var and os.environ.get(token_var):
        env["GH_TOKEN"] = os.environ[token_var]
    r = subprocess.run(cmd, capture_output=True, text=True, env=env)
    if r.returncode != 0:
        raise Fallo(f"gh {' '.join(args)} fallo (rc {r.returncode}): {r.stderr.strip()}")
    return r.stdout


def api_json(path):
    return json.loads(gh(["api", path]))


def api_raw(path):
    return gh([path], raw=True)


def parse_env(text):
    out = {}
    for linea in text.splitlines():
        linea = linea.strip()
        if linea and not linea.startswith("#") and "=" in linea:
            k, v = linea.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def leer_pines(root):
    path = os.path.join(root, "ci", "pins.env")
    try:
        env = parse_env(open(path).read())
    except OSError as e:
        raise Fallo(f"no se pudo leer {path}: {e}")
    for k in ("AIOS_GATEWAY_SHA", "AIOS_AGENTS_SHA"):
        if not SHA.match(env.get(k, "")):
            raise Fallo(f"{k} en ci/pins.env no es un SHA de 40 hex minusculas")
    return env


def fecha(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def head_de(repo, rama="develop"):
    j = api_json(f"repos/{repo}/commits/{rama}")
    if not SHA.match(j.get("sha", "")):
        raise Fallo(f"head de {repo}@{rama} sin sha valido")
    return j["sha"]


def lag(repo, base, head, ahora):
    """{commits_atras, horas, estado}: cuanto lleva `head` por delante de `base` (horas = antiguedad del commit mas viejo sin absorber)."""
    if base == head:
        return {"commits_atras": 0, "horas": 0.0, "estado": "identical"}
    j = api_json(f"repos/{repo}/compare/{base}...{head}")
    n = int(j.get("ahead_by", 0))
    cs = j.get("commits") or []
    horas = round((ahora - fecha(cs[0]["commit"]["committer"]["date"])).total_seconds() / 3600, 1) if cs else 0.0
    return {"commits_atras": n, "horas": horas if n else 0.0, "estado": j.get("status", "")}


def bundle_env(ref):
    return parse_env(api_raw(f"repos/{AGENTS_REPO}/contents/ci/engine.env?ref={ref}"))


def calcular(root, os_repo, ahora, max_h, max_commits):
    pines = leer_pines(root)
    ag_pin, gw_pin = pines["AIOS_AGENTS_SHA"], pines["AIOS_GATEWAY_SHA"]
    ag_head, gw_head = head_de(AGENTS_REPO), head_de(GATEWAY_REPO)
    os_head = head_de(os_repo)
    ag = dict(lag(AGENTS_REPO, ag_pin, ag_head, ahora), pin=ag_pin, head=ag_head)
    gw = dict(lag(GATEWAY_REPO, gw_pin, gw_head, ahora), pin=gw_pin, head=gw_head)
    bundle = bundle_env(ag_pin)
    gw_env = parse_env(api_raw(f"repos/{GATEWAY_REPO}/contents/ci/pins.env?ref=develop"))
    for nombre, valor in (("ENGINE_SHA del bundle", bundle.get("ENGINE_SHA", "")), ("GATEWAY_SHA del bundle", bundle.get("GATEWAY_SHA", "")),
                          ("AIOS_ENGINE_SHA del gateway", gw_env.get("AIOS_ENGINE_SHA", ""))):
        if not SHA.match(valor):
            raise Fallo(f"{nombre} ausente o invalido")
    ag["engine_sha"], gw["engine_sha"] = bundle["ENGINE_SHA"], gw_env["AIOS_ENGINE_SHA"]
    ag["engine_commits_atras"] = lag(os_repo, bundle["ENGINE_SHA"], os_head, ahora)["commits_atras"]
    gw["engine_commits_atras"] = lag(os_repo, gw_env["AIOS_ENGINE_SHA"], os_head, ahora)["commits_atras"]
    alertas = []
    if ag["estado"] == "diverged":
        alertas.append({"id": "agents_diverged", "severidad": "aviso", "texto": "el pin de agents NO es ancestro de develop (historia reescrita o pin en otra rama)"})
    elif ag["estado"] == "behind":
        alertas.append({"id": "agents_behind", "severidad": "aviso", "texto": "el pin de agents va POR DELANTE de develop (p. ej. un pin a una rama sin mergear): el bump no propondra nada hasta que develop lo alcance"})
    elif ag["commits_atras"] and (ag["horas"] > max_h or ag["commits_atras"] > max_commits):
        alertas.append({"id": "lag_agents", "severidad": "aviso",
                        "texto": f"AIOS_AGENTS_SHA lleva {ag['commits_atras']} commits de retraso, el mas viejo de {ag['horas']} h (umbral {max_h} h / {max_commits} commits)"})
    if gw["estado"] == "diverged":
        alertas.append({"id": "gateway_diverged", "severidad": "aviso", "texto": "el pin del gateway NO es ancestro de develop"})
    if gw["estado"] == "behind":
        alertas.append({"id": "gateway_behind", "severidad": "aviso", "texto": "el pin del gateway va POR DELANTE de develop (rama sin mergear?)"})
    if gw["commits_atras"] and gw["estado"] != "behind":
        alertas.append({"id": "lag_gateway", "severidad": "info",
                        "texto": f"AIOS_GATEWAY_SHA lleva {gw['commits_atras']} commits de retraso ({gw['horas']} h): no se bumpea solo (debe cuadrar con el Cargo.lock del motor, "
                                 "cargo --locked, y la intencion del pin no esta documentada); decision humana"})
    if bundle["GATEWAY_SHA"] != gw_pin:
        alertas.append({"id": "gateway_incoherente", "severidad": "discrepancia",
                        "texto": f"DISCREPANCIA: ci/engine.env del bundle de agents en el pin dice GATEWAY_SHA={bundle['GATEWAY_SHA'][:8]} pero os pina AIOS_GATEWAY_SHA={gw_pin[:8]}"})
    if ag["engine_commits_atras"]:
        alertas.append({"id": "motor_agents_atras", "severidad": "info", "texto": f"ENGINE_SHA del bundle de agents esta {ag['engine_commits_atras']} commits detras del head de os"})
    if gw["engine_commits_atras"]:
        alertas.append({"id": "motor_gateway_atras", "severidad": "info", "texto": f"AIOS_ENGINE_SHA del gateway esta {gw['engine_commits_atras']} commits detras del head de os"})
    return {"generado": ahora.strftime("%Y-%m-%dT%H:%M:%SZ"), "os_head": os_head, "agents": ag, "gateway": gw,
            "bundle_gateway_sha": bundle["GATEWAY_SHA"], "alertas": alertas}


def informe(res):
    l = [f"## Drift de pines agents<->os<->gateway ({res['generado']})",
         f"- agents: pin `{res['agents']['pin'][:8]}` · head develop `{res['agents']['head'][:8]}` · {res['agents']['commits_atras']} commits · {res['agents']['horas']} h",
         f"- gateway: pin `{res['gateway']['pin'][:8]}` · head develop `{res['gateway']['head'][:8]}` · {res['gateway']['commits_atras']} commits · {res['gateway']['horas']} h",
         f"- motor (head de os `{res['os_head'][:8]}`): bundle de agents a {res['agents']['engine_commits_atras']} commits, gateway a {res['gateway']['engine_commits_atras']} commits"]
    l += [f"- [{a['severidad']}] {a['texto']}" for a in res["alertas"]] or ["- sin deriva"]
    return "\n".join(l)


def cmd_drift(a):
    res = calcular(a.repo_root, a.os_repo, ahora_de(a), a.max_lag_h, a.max_lag_commits)
    if a.json:
        json.dump(res, open(a.json, "w"), ensure_ascii=False, indent=1)
    print(informe(res))
    return 1 if a.strict and any(x["severidad"] == "discrepancia" for x in res["alertas"]) else 0


def ahora_de(a):
    return fecha(a.now) if a.now else dt.datetime.now(dt.timezone.utc)


def plan_bump(a):
    pines = leer_pines(a.repo_root)
    ahora = ahora_de(a)
    ag_pin, gw_pin = pines["AIOS_AGENTS_SHA"], pines["AIOS_GATEWAY_SHA"]
    ag_head = head_de(AGENTS_REPO)
    plan = {"estado": "sin_cambios", "pin_actual": ag_pin, "nuevo_sha": ag_head, "borrador": True, "rama": "agent/pin-bump-agents-" + ag_head[:8], "diff": ""}
    if ag_head == ag_pin:
        return plan
    # B-1 (revision ronda 2): solo se propone bump si el head esta ESTRICTAMENTE por delante del pin. `behind` (pin por delante de develop, p. ej. un pin a una
    # rama aun sin mergear), `diverged` o `identical` con sha distinto revertirian o moverian de lado el pin: se informa y no se cambia nada.
    lg = lag(AGENTS_REPO, ag_pin, ag_head, ahora)
    if lg["estado"] != "ahead":
        plan.update(estado="no_procede", motivo=f"el head de agents develop ({ag_head[:8]}) no esta por delante del pin ({ag_pin[:8]}): compare = '{lg['estado']}'; "
                                                "no se propone bump (revisar a mano: pin en una rama sin mergear o historia reescrita)")
        return plan
    bundle = bundle_env(ag_head)
    if not SHA.match(bundle.get("ENGINE_SHA", "")):
        raise Fallo(f"ENGINE_SHA del bundle de agents en {ag_head[:8]} ausente o invalido")
    if bundle.get("GATEWAY_SHA") != gw_pin:
        plan.update(estado="bloqueado", motivo=f"el bundle de agents en {ag_head[:8]} trae GATEWAY_SHA={str(bundle.get('GATEWAY_SHA'))[:8]} y os pina AIOS_GATEWAY_SHA={gw_pin[:8]}: "
                                               "subir el pin de agents dejaria el bundle incoherente con el gateway (decision humana: GATEWAY_SHA no se bumpea solo)")
        return plan
    pins_path = os.path.join(a.repo_root, "ci", "pins.env")
    viejo = open(pins_path).read()
    nuevo = re.sub(r"(?m)^AIOS_AGENTS_SHA=.*$", f"AIOS_AGENTS_SHA={ag_head}", viejo)
    plan.update(estado="bump", nuevo_contenido=nuevo, commits=lg["commits_atras"], horas=lg["horas"],
                diff="".join(difflib.unified_diff(viejo.splitlines(True), nuevo.splitlines(True), "a/ci/pins.env", "b/ci/pins.env", n=0)),
                titulo=f"chore(pins): AIOS_AGENTS_SHA {ag_pin[:8]} -> {ag_head[:8]} (pin-bump automatico, T-13)")
    plan["cuerpo"] = (f"Subida automatica de `AIOS_AGENTS_SHA` al head de `develop` de standar-agents (T-13).\n\n"
                      f"| | |\n|---|---|\n| pin actual | `{ag_pin}` |\n| pin nuevo | `{ag_head}` |\n| commits nuevos | {lg['commits_atras']} |\n"
                      f"| antiguedad del mas viejo | {lg['horas']} h |\n| `GATEWAY_SHA` del bundle nuevo | `{bundle['GATEWAY_SHA']}` (== `AIOS_GATEWAY_SHA` de este repo) |\n"
                      f"| `ENGINE_SHA` del bundle nuevo | `{bundle.get('ENGINE_SHA', '')}` |\n\n"
                      "- Solo cambia la linea `AIOS_AGENTS_SHA` de `ci/pins.env`; **el pin del gateway no se toca** (debe cuadrar con el Cargo.lock del motor).\n"
                      "- Borrador: el CI del PR decide (los tests `forms_fill_*` leen el bundle de este SHA). Si falla, cerrar el PR; la siguiente corrida diaria lo reabre con el head de ese dia.\n")
    return plan


def git(root, *args, check=True):
    env = dict(os.environ)
    r = subprocess.run(["git", "-C", root, "-c", f"user.name={env.get('PIN_GIT_NAME', 'github-actions[bot]')}",
                        "-c", f"user.email={env.get('PIN_GIT_EMAIL', '41898282+github-actions[bot]@users.noreply.github.com')}", *args],
                       capture_output=True, text=True, env=env)
    if check and r.returncode != 0:
        raise Fallo(f"git {' '.join(args)} fallo: {r.stderr.strip()}")
    return r


BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"
RAMA_BOT = "agent/pin-bump-agents-"
RAMA_RE = re.compile(r"^agent/pin-bump-agents-[0-9a-f]{8}$")


def fetch_sha(a, ref):
    # NB-C: siempre RAMAS (refs/heads/<nombre>): con un tag homonimo `git fetch origin <nombre>` resuelve el tag y se validaria el commit equivocado
    git(a.repo_root, "fetch", "-q", "origin", f"refs/heads/{ref}")
    return git(a.repo_root, "rev-parse", "FETCH_HEAD").stdout.strip()


def contenido_sobre(texto, sha):
    nuevo, n = re.subn(r"(?m)^AIOS_AGENTS_SHA=.*$", f"AIOS_AGENTS_SHA={sha}", texto)
    if n != 1:
        raise Fallo("ci/pins.env de la rama base no tiene exactamente una linea AIOS_AGENTS_SHA")
    return nuevo


def ficheros_vs_base(a, base_sha, tip):
    return git(a.repo_root, "diff", "--name-only", f"{base_sha}...{tip}").stdout.split()


def pr_abiertos(rama):
    return json.loads(gh(["pr", "list", "--head", rama, "--state", "open", "--json", "number"], token_var="PIN_PR_TOKEN") or "[]")


def limpiar_ramas_viejas(a, rama_actual, base_sha):
    """N-4: borra las ramas agent/pin-bump-agents-* ANTIGUAS que son del bot (autor del ultimo commit = github-actions[bot]), tocan SOLO ci/pins.env
    y no tienen PR abierto. Nunca la actual, nunca ramas humanas ni de otro patron, nunca forzando."""
    # NB-6: borrar ramas remotas es una decision del dueño (CLAUDE.md §10.3): OPT-IN con CI_PIN_BUMP_CLEANUP=on (apagado por defecto).
    if os.environ.get("CI_PIN_BUMP_CLEANUP") != "on":
        print("limpieza de ramas viejas del bot: apagada (CI_PIN_BUMP_CLEANUP != on)")
        return
    bot = os.environ.get("PIN_GIT_EMAIL", BOT_EMAIL)
    salida = git(a.repo_root, "ls-remote", "--heads", "origin", RAMA_BOT + "*").stdout
    for linea in salida.splitlines():
        nombre = linea.split("\t")[-1].replace("refs/heads/", "", 1)
        # patron estricto: `agent/pin-bump-agents-` + 8 hex minusculas y NADA mas (sin `/`, sin sufijos): el glob de ls-remote cruza `/`
        if nombre == rama_actual or not RAMA_RE.match(nombre):
            continue
        try:
            if pr_abiertos(nombre):
                continue
            tip = fetch_sha(a, nombre)
            # autor Y committer deben ser el bot (el autor solo es falsificable con un commit ajeno; el committer lo fija `git commit` del bot)
            if git(a.repo_root, "log", "-1", "--format=%ae%n%ce", tip).stdout.split() != [bot, bot]:
                continue
            if ficheros_vs_base(a, base_sha, tip) != ["ci/pins.env"]:
                continue
            git(a.repo_root, "push", "-q", "origin", "--delete", f"refs/heads/{nombre}")
            print(f"limpieza: rama vieja del bot borrada: {nombre}")
        except Fallo as e:
            print(f"limpieza: {nombre} no se pudo evaluar/borrar ({e})", file=sys.stderr)


def aplicar(a, plan):
    # F1: `vars.CI_PIN_BUMP == 'on'` (job apply del YAML) no distingue mayusculas ni recorta: el script decide igual (on/ON/On/oN; `on `/yes/vacio no)
    if os.environ.get("CI_PIN_BUMP") not in ("on", "ON", "On", "oN"):
        raise Fallo("--apply exige CI_PIN_BUMP=on (variable de activacion del dueño; con otro valor solo se admite dry-run)", rc=4)
    rama = plan["rama"]
    if git(a.repo_root, "status", "--porcelain", "--", "ci/pins.env").stdout.strip():
        raise Fallo("ci/pins.env tiene cambios locales: no se abre el PR")
    # N-3: la rama nace de la BASE (--base), con el pins.env de la base: ni de HEAD ni del checkout local.
    base_sha = fetch_sha(a, a.base)
    base_pins = git(a.repo_root, "show", f"{base_sha}:ci/pins.env").stdout
    nuevo = contenido_sobre(base_pins, plan["nuevo_sha"])
    if nuevo == base_pins:
        plan["estado"] = "sin_cambios"
        return plan
    plan["nuevo_contenido"] = nuevo
    # B-2: `ya_abierto` SOLO con PR abierto. N-4: un PR cerrado sin merge con este mismo head NO se recrea cada dia (decision humana: `descartado`;
    # al cambiar el head de agents la rama es otra y vuelve a proponerse).
    if pr_abiertos(rama):
        plan["estado"] = "ya_abierto"
    elif json.loads(gh(["pr", "list", "--head", rama, "--state", "closed", "--json", "number,mergedAt"], token_var="PIN_PR_TOKEN") or "[]"):
        plan["estado"] = "descartado"
        plan["motivo"] = f"hay un PR cerrado para {rama}: no se recrea con el mismo head (decision humana); cambiara cuando agents develop avance"
    else:
        if git(a.repo_root, "ls-remote", "--heads", "origin", rama).stdout.strip():
            # rama remota sin PR (push ok, `gh pr create` fallo): solo se crea el PR, tras comprobar que la rama es EXACTAMENTE lo esperado
            tip = fetch_sha(a, rama)
            extra = [f for f in ficheros_vs_base(a, base_sha, tip) if f != "ci/pins.env"]
            if extra:
                raise Fallo(f"la rama remota {rama} toca ficheros ademas de ci/pins.env ({', '.join(extra)}): no se abre PR (revisar a mano)")
            if git(a.repo_root, "show", f"{tip}:ci/pins.env").stdout != nuevo:
                raise Fallo(f"la rama remota {rama} existe con otro contenido de ci/pins.env: no se abre PR (revisar a mano)")
        else:
            publicar_rama(a, plan, rama, base_sha)
        gh(["pr", "create", "--draft", "--base", a.base, "--head", rama, "--title", plan["titulo"], "--body", plan["cuerpo"]], token_var="PIN_PR_TOKEN")
        plan["estado"] = "abierto"
    limpiar_ramas_viejas(a, rama, base_sha)
    return plan


def publicar_rama(a, plan, rama, base_sha):
    origen = git(a.repo_root, "rev-parse", "--abbrev-ref", "HEAD").stdout.strip()
    if origen == "HEAD":
        origen = git(a.repo_root, "rev-parse", "HEAD").stdout.strip()
    git(a.repo_root, "checkout", "-q", "-b", rama, base_sha)
    ok = False
    try:
        open(os.path.join(a.repo_root, "ci", "pins.env"), "w").write(plan["nuevo_contenido"])
        v = subprocess.run(["bash", "scripts/ci/read-pins.sh", "ci/pins.env"], cwd=a.repo_root, capture_output=True, text=True)
        if v.returncode != 0:
            raise Fallo("read-pins.sh rechazo el pins.env nuevo: " + (v.stdout + v.stderr).strip())
        # P13: solo ci/pins.env entra al commit (otros cambios locales, tracked o no, se quedan fuera y se conservan)
        git(a.repo_root, "add", "--", "ci/pins.env")
        git(a.repo_root, "commit", "-q", "-m", plan["titulo"], "--", "ci/pins.env")
        git(a.repo_root, "push", "-q", "origin", rama)          # sin force: una rama existente se detecta en aplicar()
        ok = True
    finally:
        if not ok:
            git(a.repo_root, "reset", "-q", "HEAD", "--", "ci/pins.env", check=False)   # N-2: no dejar ci/pins.env staged
            git(a.repo_root, "checkout", "-q", "--", "ci/pins.env", check=False)
        git(a.repo_root, "checkout", "-q", origen, check=False)   # sin -f: no se descarta trabajo local ajeno
        if not ok:
            git(a.repo_root, "branch", "-q", "-D", rama, check=False)


def cmd_bump(a):
    plan = plan_bump(a)
    if plan["estado"] == "bump" and a.apply:
        plan = aplicar(a, plan)
    salida = {k: v for k, v in plan.items() if k != "nuevo_contenido"}
    if a.json:
        json.dump(salida, open(a.json, "w"), ensure_ascii=False, indent=1)
    if not a.apply and plan["estado"] == "bump":
        print("DRY-RUN (no se escribe, no se empuja, no se abre PR). Plan:")
    print(f"estado: {plan['estado']}")
    if plan.get("motivo"):
        print(plan["motivo"])
    if plan.get("diff"):
        print(plan["diff"])
    return 3 if plan["estado"] == "bloqueado" else 0


def main(argv):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    for n in ("drift", "bump"):
        s = sub.add_parser(n)
        s.add_argument("--repo-root", default=".")
        s.add_argument("--os-repo", default=os.environ.get("GITHUB_REPOSITORY", "Standar-ai/standar-ai-os"))
        s.add_argument("--now")
        s.add_argument("--json")
        if n == "drift":
            s.add_argument("--strict", action="store_true")
            s.add_argument("--max-lag-h", type=float, default=24.0)
            s.add_argument("--max-lag-commits", type=int, default=20)
        else:
            s.add_argument("--apply", action="store_true")
            s.add_argument("--base", default="develop")
    a = p.parse_args(argv)
    try:
        return cmd_drift(a) if a.cmd == "drift" else cmd_bump(a)
    except Fallo as e:
        print(f"pin_drift: {e}", file=sys.stderr)
        return e.rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
