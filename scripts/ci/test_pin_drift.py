"""T-13 (os): pruebas de scripts/ci/pin_drift.py (drift check agents<->os<->gateway y pin-bump). Sin red: `gh` es un doble
(scripts/ci/pin-drift-fixtures/fake-gh) con respuestas con la FORMA de la API de GitHub (commits, compare, contents raw); git es real
(repo temporal con remoto bare local). Criterio PRV del plan: «bump y discrepancia simulados detectados en 1 ejecucion»."""
import json
import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
SCRIPT = os.path.join(HERE, "pin_drift.py")
FAKE = os.path.join(HERE, "pin-drift-fixtures", "fake-gh")
OS, AG, GW = "Standar-ai/standar-ai-os", "Standar-ai/standar-agents", "Standar-ai/standar-ai-gateway"
NOW = "2026-12-19T12:00:00Z"
H = lambda c: {"g": "1", "o": "0", "h": "2", "z": "3", "p": "4"}.get(c, c) * 40  # sha de 40 hex (letras a-f/digitos)


def fname(path):
    return path.replace("/", "_").replace("?", "_").replace("=", "_")


class Base(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.api = os.path.join(self.d, "api"); os.makedirs(self.api)
        self.root = os.path.join(self.d, "os"); os.makedirs(os.path.join(self.root, "ci"))
        self.env = dict(os.environ, PIN_GH=FAKE, FAKE_GH_DIR=self.api)
        self.env.pop("CI_PIN_BUMP", None)
        # pines de os: gateway g*, agents a*
        self.pins(H("g"), H("a"))

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def pins(self, gw, ag):
        with open(os.path.join(self.root, "ci", "pins.env"), "w") as f:
            f.write(f"# comentario\nAIOS_GATEWAY_SHA={gw}\n# otro\nAIOS_AGENTS_SHA={ag}\nAIOS_AUTO_DEPLOY=true\nAIOS_EXPECTED_IMAGE_DIGEST=\n")

    def put(self, path, body):
        with open(os.path.join(self.api, fname(path)), "w") as f:
            f.write(body if isinstance(body, str) else json.dumps(body))

    def head(self, repo, sha, date="2026-12-19T08:00:00Z", branch="develop"):
        self.put(f"repos/{repo}/commits/{branch}", {"sha": sha, "commit": {"committer": {"date": date}}})

    def compare(self, repo, base, head, n, oldest="2026-12-19T08:00:00Z", status=None):
        commits = [{"sha": f"{i:040x}", "commit": {"committer": {"date": oldest}}} for i in range(n)]
        self.put(f"repos/{repo}/compare/{base}...{head}", {"status": status or ("identical" if n == 0 else "ahead"), "ahead_by": n, "commits": commits})

    def contents(self, repo, path, ref, body):
        self.put(f"repos/{repo}/contents/{path}?ref={ref}", body)

    def escena_limpia(self, agents_head=None, os_head=H("o")):
        """Todo al dia: pin == head en agents y gateway; bundle coherente con el gateway pin; gateway/agents apuntan al head de os."""
        agents_head = agents_head or H("a")
        self.head(AG, agents_head); self.head(GW, H("g"))
        self.compare(AG, H("a"), agents_head, 0 if agents_head == H("a") else 1)
        self.compare(GW, H("g"), H("g"), 0)
        self.contents(AG, "ci/engine.env", H("a"), f"ENGINE_SHA={os_head}\nGATEWAY_SHA={H('g')}\n")
        self.contents(GW, "ci/pins.env", "develop", f"AIOS_ENGINE_SHA={os_head}\nAIOS_AUTO_DEPLOY=true\n")
        self.compare(OS, os_head, os_head, 0)
        self.head(OS, os_head)

    def run_cli(self, *args, env=None):
        e = dict(self.env, **(env or {}))
        return subprocess.run(["python3", SCRIPT, *args], capture_output=True, text=True, env=e, cwd=self.root)

    def drift(self, *extra, env=None):
        return self.run_cli("drift", "--repo-root", self.root, "--os-repo", OS, "--now", NOW, "--json", os.path.join(self.d, "r.json"), *extra, env=env)

    def result(self):
        with open(os.path.join(self.d, "r.json")) as f:
            return json.load(f)

    def calls(self):
        p = os.path.join(self.api, "calls.log")
        return open(p).read() if os.path.exists(p) else ""


class Drift(Base):
    def test_sin_deriva(self):
        self.escena_limpia()
        r = self.drift()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("sin deriva", r.stdout)
        self.assertEqual(self.result()["alertas"], [])

    def test_agents_atrasado_mas_de_24h(self):
        self.escena_limpia()
        self.head(AG, H("b")); self.compare(AG, H("a"), H("b"), 3, oldest="2026-12-17T10:00:00Z")  # 50 h
        self.contents(AG, "ci/engine.env", H("a"), f"ENGINE_SHA={H('o')}\nGATEWAY_SHA={H('g')}\n")
        r = self.drift()
        self.assertEqual(r.returncode, 0, r.stderr)
        a = self.result()["agents"]
        self.assertEqual((a["commits_atras"], a["horas"]), (3, 50.0))
        self.assertIn("lag_agents", [x["id"] for x in self.result()["alertas"]])
        self.assertIn("50.0 h", r.stdout)

    def test_umbral_configurable_y_dentro_de_umbral_no_alerta(self):
        self.escena_limpia()
        self.head(AG, H("b")); self.compare(AG, H("a"), H("b"), 2, oldest="2026-12-19T00:00:00Z")  # 12 h
        r = self.drift("--max-lag-h", "24")
        self.assertNotIn("lag_agents", [x["id"] for x in self.result()["alertas"]])
        r = self.drift("--max-lag-h", "6")
        self.assertIn("lag_agents", [x["id"] for x in self.result()["alertas"]])

    def test_gateway_13_commits_atras_es_informativo_y_no_se_bumpea(self):
        self.escena_limpia()
        self.head(GW, H("h")); self.compare(GW, H("g"), H("h"), 13, oldest="2026-12-10T00:00:00Z")
        r = self.drift()
        res = self.result()
        self.assertEqual(res["gateway"]["commits_atras"], 13)
        ids = [x["id"] for x in res["alertas"]]
        self.assertIn("lag_gateway", ids)
        self.assertEqual([x for x in res["alertas"] if x["id"] == "lag_gateway"][0]["severidad"], "info")
        self.assertIn("no se bumpea", r.stdout)  # Cargo.lock del motor / intencion del pin desconocida

    def test_discrepancia_gateway_del_bundle_vs_pin_de_os(self):
        self.escena_limpia()
        self.contents(AG, "ci/engine.env", H("a"), f"ENGINE_SHA={H('o')}\nGATEWAY_SHA={H('z')}\n")
        r = self.drift()
        self.assertEqual(r.returncode, 0)  # informe, no bloquea
        ids = [x["id"] for x in self.result()["alertas"]]
        self.assertIn("gateway_incoherente", ids)
        self.assertIn("DISCREPANCIA", r.stdout)
        self.assertEqual(self.drift("--strict").returncode, 1)

    def test_bump_y_discrepancia_se_detectan_en_una_ejecucion(self):
        self.escena_limpia()
        self.head(AG, H("b")); self.compare(AG, H("a"), H("b"), 1, oldest="2026-12-19T10:00:00Z")
        self.contents(AG, "ci/engine.env", H("a"), f"ENGINE_SHA={H('o')}\nGATEWAY_SHA={H('z')}\n")
        self.drift()
        ids = [x["id"] for x in self.result()["alertas"]]
        self.assertIn("gateway_incoherente", ids)
        self.assertEqual(self.result()["agents"]["commits_atras"], 1)

    def test_motor_del_bundle_y_del_gateway_atras_del_head_de_os(self):
        self.escena_limpia()
        self.head(OS, H("p"))
        self.compare(OS, H("o"), H("p"), 5, oldest="2026-12-15T00:00:00Z")
        self.drift()
        res = self.result()
        self.assertEqual(res["agents"]["engine_commits_atras"], 5)
        self.assertEqual(res["gateway"]["engine_commits_atras"], 5)

    def test_diverged_se_reporta(self):
        self.escena_limpia()
        self.head(AG, H("b")); self.compare(AG, H("a"), H("b"), 2, status="diverged")
        self.drift()
        self.assertIn("agents_diverged", [x["id"] for x in self.result()["alertas"]])

    def test_error_de_api_falla_cerrado_no_declara_sin_deriva(self):
        self.escena_limpia()
        os.unlink(os.path.join(self.api, fname(f"repos/{AG}/commits/develop")))
        r = self.drift()
        self.assertEqual(r.returncode, 2)
        self.assertNotIn("sin deriva", r.stdout)
        self.assertIn("404", r.stderr)

    def test_solo_get(self):
        self.escena_limpia(); self.drift()
        self.assertNotIn("METODO NO GET", self.calls())
        self.assertNotIn("pr create", self.calls())

    def test_pins_invalidos_fallan(self):
        self.escena_limpia(); self.pins("xyz", H("a"))
        self.assertEqual(self.drift().returncode, 2)


class Bump(Base):
    def escena_bump(self):
        self.escena_limpia(agents_head=H("b"))
        self.compare(AG, H("a"), H("b"), 4, oldest="2026-12-18T00:00:00Z")
        self.contents(AG, "ci/engine.env", H("b"), f"ENGINE_SHA={H('o')}\nGATEWAY_SHA={H('g')}\n")

    def bump(self, *extra, env=None):
        return self.run_cli("bump", "--repo-root", self.root, "--os-repo", OS, "--now", NOW, "--json", os.path.join(self.d, "b.json"), *extra, env=env)

    def plan(self):
        return json.load(open(os.path.join(self.d, "b.json")))

    def test_dry_run_por_defecto_no_escribe_ni_abre_pr(self):
        self.escena_bump()
        antes = open(os.path.join(self.root, "ci", "pins.env")).read()
        r = self.bump()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(open(os.path.join(self.root, "ci", "pins.env")).read(), antes)
        p = self.plan()
        self.assertEqual((p["estado"], p["nuevo_sha"], p["rama"]), ("bump", H("b"), "agent/pin-bump-agents-" + "b" * 8))
        self.assertTrue(p["borrador"])
        self.assertIn("DRY-RUN", r.stdout)
        self.assertNotIn("pr create", self.calls())
        self.assertNotIn("METODO NO GET", self.calls())

    def test_sin_cambios_si_el_pin_ya_es_el_head(self):
        self.escena_limpia()
        r = self.bump()
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.plan()["estado"], "sin_cambios")

    def test_bloqueado_si_el_bundle_nuevo_no_cuadra_con_el_gateway_pin(self):
        self.escena_bump()
        self.contents(AG, "ci/engine.env", H("b"), f"ENGINE_SHA={H('o')}\nGATEWAY_SHA={H('z')}\n")
        r = self.bump()
        self.assertEqual(r.returncode, 3)
        self.assertEqual(self.plan()["estado"], "bloqueado")
        self.assertIn("GATEWAY_SHA", r.stdout)

    def test_nunca_toca_el_pin_del_gateway(self):
        self.escena_bump()
        self.head(GW, H("h")); self.compare(GW, H("g"), H("h"), 13)
        self.bump()
        diff = self.plan()["diff"]
        self.assertIn("AIOS_AGENTS_SHA", diff)
        self.assertNotIn("AIOS_GATEWAY_SHA", [l[1:].split("=")[0] for l in diff.splitlines() if l[:1] in "+-"])

    def test_apply_sin_variable_activada_se_rechaza(self):
        self.escena_bump()
        r = self.bump("--apply")
        self.assertEqual(r.returncode, 4)
        self.assertIn("CI_PIN_BUMP", r.stderr)
        self.assertNotIn("pr create", self.calls())

    def test_apply_con_dry_run_en_la_variable_se_rechaza(self):
        self.escena_bump()
        r = self.bump("--apply", env={"CI_PIN_BUMP": "dry-run"})
        self.assertEqual(r.returncode, 4)

    def git_repo(self):
        """Repo de os temporal con remoto bare local + read-pins.sh real."""
        bare = os.path.join(self.d, "origin.git")
        subprocess.run(["git", "init", "-q", "--bare", "-b", "develop", bare], check=True)
        g = lambda *a: subprocess.run(["git", "-C", self.root, "-c", "user.name=t", "-c", "user.email=t@t", *a], check=True, capture_output=True, text=True)
        subprocess.run(["git", "init", "-q", "-b", "develop", self.root], check=True)
        os.makedirs(os.path.join(self.root, "scripts", "ci"), exist_ok=True)
        shutil.copy(os.path.join(REPO, "scripts", "ci", "read-pins.sh"), os.path.join(self.root, "scripts", "ci", "read-pins.sh"))
        g("add", "-A"); g("commit", "-q", "-m", "base"); g("remote", "add", "origin", bare); g("push", "-q", "origin", "develop")
        return g, bare

    def test_apply_activado_abre_pr_borrador_con_solo_la_linea_de_agents(self):
        self.escena_bump()
        g, bare = self.git_repo()
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        ramas = subprocess.run(["git", "-C", bare, "branch", "--list"], capture_output=True, text=True).stdout
        self.assertIn("agent/pin-bump-agents-" + "b" * 8, ramas)
        diff = subprocess.run(["git", "-C", bare, "diff", "develop", "agent/pin-bump-agents-" + "b" * 8], capture_output=True, text=True).stdout
        cambios = [l for l in diff.splitlines() if l[:1] in "+-" and not l.startswith(("+++", "---"))]
        self.assertEqual(cambios, [f"-AIOS_AGENTS_SHA={H('a')}", f"+AIOS_AGENTS_SHA={H('b')}"])
        self.assertIn("pr create", self.calls())
        self.assertIn("--draft", self.calls())
        # develop local no se movio y el arbol de trabajo vuelve a develop limpio
        self.assertEqual(g("rev-parse", "--abbrev-ref", "HEAD").stdout.strip(), "develop")
        self.assertEqual(g("status", "--porcelain").stdout, "")

    def test_apply_idempotente_si_la_rama_ya_existe_no_abre_otro_pr(self):
        self.escena_bump()
        g, bare = self.git_repo()
        self.assertEqual(self.bump("--apply", env={"CI_PIN_BUMP": "on"}).returncode, 0)
        n = self.calls().count("pr create OK")
        self.put("prlist_agent_pin-bump-agents-" + "b" * 8, '[{"number": 1}]')   # el PR ya existe y esta abierto
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.calls().count("pr create OK"), n)
        self.assertEqual(self.plan()["estado"], "ya_abierto")

    # --- ronda 3 ---
    def test_B1_behind_y_diverged_no_proponen_bump(self):
        for st in ("behind", "diverged"):
            self.escena_bump()
            self.compare(AG, H("a"), H("b"), 4, status=st)
            g, bare = self.git_repo()
            antes = open(os.path.join(self.root, "ci", "pins.env")).read()
            r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            p = self.plan()
            self.assertEqual(p["estado"], "no_procede", st)
            self.assertIn(st, p["motivo"])
            self.assertEqual(open(os.path.join(self.root, "ci", "pins.env")).read(), antes)
            self.assertNotIn("pr create", self.calls())
            self.assertEqual(subprocess.run(["git", "-C", bare, "branch", "--format=%(refname:short)"], capture_output=True, text=True).stdout.split(), ["develop"])
            shutil.rmtree(self.root); os.makedirs(os.path.join(self.root, "ci")); self.pins(H("g"), H("a"))
            shutil.rmtree(bare)
            os.unlink(os.path.join(self.api, "calls.log")) if os.path.exists(os.path.join(self.api, "calls.log")) else None

    def test_B1_identical_con_head_distinto_tampoco(self):
        self.escena_bump(); self.compare(AG, H("a"), H("b"), 0, status="identical")
        self.bump()
        self.assertEqual(self.plan()["estado"], "no_procede")

    def test_B2_pr_create_falla_tras_el_push_la_siguiente_corrida_crea_solo_el_pr(self):
        self.escena_bump()
        g, bare = self.git_repo()
        rama = "agent/pin-bump-agents-" + "b" * 8
        open(os.path.join(self.api, "fail_pr_create"), "w").close()
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertNotEqual(r.returncode, 0)                      # no miente: falla visible
        self.assertIn(rama, subprocess.run(["git", "-C", bare, "branch", "--list"], capture_output=True, text=True).stdout)
        self.assertEqual(g("status", "--porcelain").stdout, "")
        os.unlink(os.path.join(self.api, "fail_pr_create"))        # el dueño activa «Allow Actions to create PRs»
        tip = subprocess.run(["git", "-C", bare, "rev-parse", rama], capture_output=True, text=True).stdout
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.plan()["estado"], "abierto")
        self.assertEqual(self.calls().count("pr create OK"), 1)   # ahora si hay PR
        self.assertEqual(subprocess.run(["git", "-C", bare, "rev-parse", rama], capture_output=True, text=True).stdout, tip)  # sin nuevo push/commit

    def test_rama_remota_con_otro_contenido_no_abre_pr(self):
        self.escena_bump()
        g, bare = self.git_repo()
        rama = "agent/pin-bump-agents-" + "b" * 8
        g("checkout", "-q", "-b", rama)
        with open(os.path.join(self.root, "ci", "pins.env"), "a") as f:
            f.write("# contenido ajeno\n")
        g("commit", "-q", "-am", "ajeno"); g("push", "-q", "origin", rama); g("checkout", "-q", "develop"); g("branch", "-q", "-D", rama)
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("otro contenido", r.stderr)
        self.assertNotIn("pr create OK", self.calls())

    def test_ya_abierto_solo_con_pr_abierto(self):
        self.escena_bump()
        g, bare = self.git_repo()
        self.put("prlist_agent_pin-bump-agents-" + "b" * 8, '[{"number": 7}]')
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.plan()["estado"], "ya_abierto")
        self.assertNotIn("pr create OK", self.calls())
        self.assertEqual(subprocess.run(["git", "-C", bare, "branch", "--format=%(refname:short)"], capture_output=True, text=True).stdout.split(), ["develop"])  # no empujo nada

    def test_P7_read_pins_que_rechaza_aborta_sin_push_ni_pr(self):
        self.escena_bump()
        g, bare = self.git_repo()
        open(os.path.join(self.root, "scripts", "ci", "read-pins.sh"), "w").write("echo rechazado; exit 1\n")
        g("add", "-A"); g("commit", "-q", "-m", "validador estricto"); g("push", "-q", "origin", "develop")
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("read-pins", r.stderr)
        self.assertEqual(subprocess.run(["git", "-C", bare, "branch", "--format=%(refname:short)"], capture_output=True, text=True).stdout.split(), ["develop"])
        self.assertNotIn("pr create", self.calls())
        self.assertEqual(g("status", "--porcelain").stdout, "")

    def test_P11_pins_env_sucio_no_se_toca(self):
        self.escena_bump()
        g, bare = self.git_repo()
        with open(os.path.join(self.root, "ci", "pins.env"), "a") as f:
            f.write("# cambio local sin commit\n")
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("cambios locales", r.stderr)
        self.assertEqual(subprocess.run(["git", "-C", bare, "branch", "--format=%(refname:short)"], capture_output=True, text=True).stdout.split(), ["develop"])
        self.assertIn("cambio local sin commit", open(os.path.join(self.root, "ci", "pins.env")).read())

    def test_P13_solo_pins_env_entra_al_commit(self):
        self.escena_bump()
        g, bare = self.git_repo()
        open(os.path.join(self.root, "otro-untracked.txt"), "w").write("x")
        open(os.path.join(self.root, "scripts", "ci", "read-pins.sh"), "a").write("\n# modificado sin commit\n")
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        rama = "agent/pin-bump-agents-" + "b" * 8
        archivos = subprocess.run(["git", "-C", bare, "diff", "--name-only", "develop", rama], capture_output=True, text=True).stdout.split()
        self.assertEqual(archivos, ["ci/pins.env"])
        self.assertTrue(os.path.exists(os.path.join(self.root, "otro-untracked.txt")))   # no se perdio trabajo ajeno al volver

    def test_P15_sha_del_head_invalido_falla(self):
        self.escena_bump()
        self.head(AG, "no-es-un-sha"); self.compare(AG, H("a"), "no-es-un-sha", 4)
        self.contents(AG, "ci/engine.env", "no-es-un-sha", f"ENGINE_SHA={H('o')}\nGATEWAY_SHA={H('g')}\n")
        r = self.bump()
        self.assertEqual(r.returncode, 2)
        self.assertIn("sin sha valido", r.stderr)
        self.escena_bump()
        self.contents(AG, "ci/engine.env", H("b"), f"ENGINE_SHA=zzz\nGATEWAY_SHA={H('g')}\n")
        r = self.bump()
        self.assertEqual(r.returncode, 2)
        self.assertIn("ENGINE_SHA", r.stderr)

    # --- ronda 4 ---
    RAMA = "agent/pin-bump-agents-" + "b" * 8

    def ramas(self, bare):
        return subprocess.run(["git", "-C", bare, "branch", "--format=%(refname:short)"], capture_output=True, text=True).stdout.split()

    def test_N1_rama_remota_con_otros_ficheros_es_error(self):
        self.escena_bump()
        g, bare = self.git_repo()
        g("checkout", "-q", "-b", self.RAMA)
        nuevo = open(os.path.join(self.root, "ci", "pins.env")).read().replace(f"AIOS_AGENTS_SHA={H('a')}", f"AIOS_AGENTS_SHA={H('b')}")
        open(os.path.join(self.root, "ci", "pins.env"), "w").write(nuevo)
        open(os.path.join(self.root, "evil.sh"), "w").write("echo x\n")
        g("add", "-A"); g("commit", "-q", "-m", "con extra"); g("push", "-q", "origin", self.RAMA); g("checkout", "-q", "develop"); g("branch", "-q", "-D", self.RAMA)
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("evil.sh", r.stderr)
        self.assertNotIn("pr create OK", self.calls())

    def test_N2_fallo_del_commit_no_deja_pins_env_staged(self):
        self.escena_bump()
        g, bare = self.git_repo()
        hook = os.path.join(self.root, ".git", "hooks", "pre-commit")
        open(hook, "w").write("#!/bin/sh\nexit 1\n"); os.chmod(hook, 0o755)
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(g("status", "--porcelain").stdout, "")
        self.assertEqual(g("rev-parse", "--abbrev-ref", "HEAD").stdout.strip(), "develop")
        self.assertNotIn(self.RAMA, g("branch", "--format=%(refname:short)").stdout.split())

    def test_N3_la_rama_nace_de_la_base_no_de_head(self):
        self.escena_bump()
        g, bare = self.git_repo()
        g("checkout", "-q", "-b", "feat")
        open(os.path.join(self.root, "feat.txt"), "w").write("trabajo ajeno\n"); g("add", "-A"); g("commit", "-q", "-m", "commit de feat")
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        archivos = subprocess.run(["git", "-C", bare, "diff", "--name-only", "develop", self.RAMA], capture_output=True, text=True).stdout.split()
        self.assertEqual(archivos, ["ci/pins.env"])
        padre = subprocess.run(["git", "-C", bare, "rev-parse", self.RAMA + "^"], capture_output=True, text=True).stdout.strip()
        self.assertEqual(padre, subprocess.run(["git", "-C", bare, "rev-parse", "develop"], capture_output=True, text=True).stdout.strip())
        self.assertEqual(g("rev-parse", "--abbrev-ref", "HEAD").stdout.strip(), "feat")

    def test_N3_el_contenido_sale_de_pins_env_de_la_base(self):
        # un cambio humano ya mergeado en la base (p. ej. AIOS_AUTO_DEPLOY) no se pierde aunque el checkout local este atrasado
        self.escena_bump()
        g, bare = self.git_repo()
        otro = os.path.join(self.d, "otro"); subprocess.run(["git", "clone", "-q", bare, otro], check=True)
        h = lambda *a: subprocess.run(["git", "-C", otro, "-c", "user.name=t", "-c", "user.email=t@t", *a], check=True, capture_output=True, text=True)
        pe = os.path.join(otro, "ci", "pins.env"); txt0 = open(pe).read(); open(pe, "w").write(txt0.replace("AIOS_AUTO_DEPLOY=true", "AIOS_AUTO_DEPLOY=false"))
        h("commit", "-q", "-am", "kill switch"); h("push", "-q", "origin", "develop")
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        txt = subprocess.run(["git", "-C", bare, "show", self.RAMA + ":ci/pins.env"], capture_output=True, text=True).stdout
        self.assertIn("AIOS_AUTO_DEPLOY=false", txt)
        self.assertIn(f"AIOS_AGENTS_SHA={H('b')}", txt)

    def test_N4_pr_cerrado_sin_merge_no_se_recrea(self):
        self.escena_bump()
        g, bare = self.git_repo()
        self.put("prclosed_agent_pin-bump-agents-" + "b" * 8, '[{"number": 3, "mergedAt": null}]')
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.plan()["estado"], "descartado")
        self.assertNotIn("pr create OK", self.calls())
        self.assertEqual(self.ramas(bare), ["develop"])

    def empujar_rama_vieja(self, g, nombre, autor_bot=True, extra=False, committer_bot=None):
        g("checkout", "-q", "-b", nombre)
        pe = os.path.join(self.root, "ci", "pins.env"); open(pe, "a").write("# viejo\n")
        if extra:
            open(os.path.join(self.root, "x.txt"), "w").write("x")
        g("add", "-A")
        email = "41898282+github-actions[bot]@users.noreply.github.com" if autor_bot else "humano@x.com"
        bot = "41898282+github-actions[bot]@users.noreply.github.com"
        cemail = email if committer_bot is None else (bot if committer_bot else "humano@x.com")
        env = dict(os.environ, GIT_AUTHOR_NAME="n", GIT_AUTHOR_EMAIL=email, GIT_COMMITTER_NAME="n", GIT_COMMITTER_EMAIL=cemail)
        subprocess.run(["git", "-C", self.root, "commit", "-q", "-m", "viejo"], check=True, capture_output=True, env=env)
        g("push", "-q", "origin", nombre); g("checkout", "-q", "develop"); g("branch", "-q", "-D", nombre)

    def test_N4_limpia_ramas_viejas_del_bot_sin_pr_abierto(self):
        self.escena_bump()
        g, bare = self.git_repo()
        vieja, conpr, humana, otro_tipo, conextra = ("agent/pin-bump-agents-" + c * 8 for c in "12345")
        self.empujar_rama_vieja(g, vieja); self.empujar_rama_vieja(g, conpr); self.empujar_rama_vieja(g, humana, autor_bot=False)
        self.empujar_rama_vieja(g, conextra, extra=True)
        self.empujar_rama_vieja(g, "agent/otra-cosa")
        self.put("prlist_" + conpr.replace("/", "_"), '[{"number": 9}]')
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on", "CI_PIN_BUMP_CLEANUP": "on"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        quedan = set(self.ramas(bare))
        self.assertNotIn(vieja, quedan)                     # vieja, del bot, sin PR: borrada
        self.assertIn(conpr, quedan)                        # con PR abierto: se conserva
        self.assertIn(humana, quedan)                       # no es del bot: no se toca
        self.assertIn(conextra, quedan)                     # toca mas que ci/pins.env: no se toca
        self.assertIn("agent/otra-cosa", quedan)            # otro patron: no se toca
        self.assertIn(self.RAMA, quedan)                    # la nueva
        self.assertNotIn("--force", self.calls())

    def test_NB6_la_limpieza_es_opt_in_sin_variable_no_borra_nada(self):
        # borrar ramas remotas es reserva del dueño (CLAUDE.md §10.3): apagado por defecto, solo con CI_PIN_BUMP_CLEANUP=on
        self.escena_bump()
        g, bare = self.git_repo()
        vieja = "agent/pin-bump-agents-" + "1" * 8
        self.empujar_rama_vieja(g, vieja)
        for extra in ({}, {"CI_PIN_BUMP_CLEANUP": "off"}, {"CI_PIN_BUMP_CLEANUP": "true"}, {"CI_PIN_BUMP_CLEANUP": "ON "}):
            r = self.bump("--apply", env=dict({"CI_PIN_BUMP": "on"}, **extra))
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn(vieja, self.ramas(bare), extra)
        self.assertNotIn("limpieza: rama vieja", r.stdout)

    def test_NB6_casos_hostiles_no_se_borran(self):
        self.escena_bump()
        g, bare = self.git_repo()
        hostiles = ["agent/pin-bump-agents-docs-fix", "agent/pin-bump-agents-zz/sub", "agent/pin-bump-agents/12345678",
                    "agent/pin-bump-agents-ABCDEF12", "agent/pin-bump-agents-1234567", "agent/pin-bump-agents-123456789", "agent/pin-bump-agents-1234567g"]
        for h in hostiles:
            self.empujar_rama_vieja(g, h)
        author_bot_committer_humano = "agent/pin-bump-agents-" + "6" * 8
        self.empujar_rama_vieja(g, author_bot_committer_humano, committer_bot=False)
        borrable = "agent/pin-bump-agents-" + "7" * 8
        self.empujar_rama_vieja(g, borrable)
        r = self.bump("--apply", env={"CI_PIN_BUMP": "on", "CI_PIN_BUMP_CLEANUP": "on"})
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        quedan = set(self.ramas(bare))
        for h in hostiles + [author_bot_committer_humano]:
            self.assertIn(h, quedan, h)
        self.assertNotIn(borrable, quedan)

    def test_N4_dry_run_no_borra_nada(self):
        self.escena_bump()
        g, bare = self.git_repo()
        vieja = "agent/pin-bump-agents-" + "1" * 8
        self.empujar_rama_vieja(g, vieja)
        self.bump(env={"CI_PIN_BUMP_CLEANUP": "on"})
        self.assertIn(vieja, self.ramas(bare))

    def test_N5_drift_alerta_con_pin_por_delante(self):
        self.escena_limpia()
        self.head(AG, H("b")); self.compare(AG, H("a"), H("b"), 2, status="behind")
        self.drift()
        self.assertIn("agents_behind", [x["id"] for x in self.result()["alertas"]])
        self.escena_limpia()
        self.head(GW, H("h")); self.compare(GW, H("g"), H("h"), 1, status="behind")
        self.drift()
        self.assertIn("gateway_behind", [x["id"] for x in self.result()["alertas"]])

    def test_nunca_force_push(self):
        # NB-8: ni `--force*`, ni `-f`, ni refspec con `+` (force por refspec), ni `--delete` forzado, en el codigo (no comentarios)
        import re
        codigo = "\n".join(l for l in open(SCRIPT).read().splitlines() if not l.lstrip().startswith("#"))
        codigo = re.sub(r'"""[\s\S]*?"""', "", codigo)
        self.assertNotRegex(codigo, r"--force")
        self.assertNotRegex(codigo, r"""["']-[A-Za-z]*f[A-Za-z]*["']""")          # "-f", "-qf", "-fq"
        self.assertNotRegex(codigo, r"""["']\+refs?/|["']\+[A-Za-z]""")          # refspec forzado '+rama'



class Contratos(unittest.TestCase):
    """El workflow y los scripts cumplen las reglas de seguridad del repo (I-10 / sin PR por defecto)."""
    def setUp(self):
        import re
        self.wf = open(os.path.join(REPO, ".github", "workflows", "pin-bump.yml")).read()
        self.code = "\n".join(l for l in self.wf.splitlines() if not l.strip().startswith("#"))
        cuerpo = self.code[self.code.index("\njobs:"):]
        partes = re.split(r"(?m)^  ([a-z][a-z0-9-]*):\s*$", cuerpo)
        self.jobs = dict(zip(partes[1::2], partes[2::2]))

    def test_tres_jobs_separados(self):
        self.assertEqual(sorted(self.jobs), ["apply", "drift", "plan"])

    def test_solo_schedule_y_dispatch_nunca_pull_request(self):
        self.assertIn("schedule:", self.code)
        self.assertIn("workflow_dispatch:", self.code)
        self.assertNotRegex(self.code, r"pull_request|workflow_run|issue_comment")

    def test_apagado_por_defecto(self):
        for j in ("drift", "plan"):
            self.assertRegex(self.jobs[j], r"vars\.CI_PIN_BUMP == 'on' \|\| vars\.CI_PIN_BUMP == 'dry-run'")
        self.assertRegex(self.jobs["apply"], r"if: .*vars\.CI_PIN_BUMP == 'on'")
        self.assertNotIn("dry-run", self.jobs["apply"].split("steps:")[0])   # apply nunca corre en dry-run

    def test_todos_los_jobs_solo_en_la_rama_por_defecto(self):
        # N-11: un workflow_dispatch desde otra rama usaria SU copia del workflow/script con el token
        for j, c in self.jobs.items():
            self.assertIn("github.ref == format('refs/heads/{0}', github.event.repository.default_branch)", c.split("steps:")[0], j)

    def test_permisos_de_escritura_solo_en_apply(self):
        for j in ("drift", "plan"):
            self.assertNotIn("write", self.jobs[j], j)
            self.assertIn("contents: read", self.jobs[j])
        self.assertIn("contents: write", self.jobs["apply"])
        self.assertIn("pull-requests: write", self.jobs["apply"])
        self.assertNotIn("write", self.code[:self.code.index("\njobs:")])

    def test_plan_y_drift_sin_credenciales_persistidas_apply_si(self):
        for j in ("drift", "plan"):
            self.assertIn("persist-credentials: false", self.jobs[j], j)
        self.assertNotIn("persist-credentials: false", self.jobs["apply"])

    def test_apply_depende_del_plan_y_usa_apply(self):
        self.assertIn("needs: plan", self.jobs["apply"])
        self.assertIn("--apply", self.jobs["apply"])
        for j in ("drift", "plan"):
            self.assertNotIn("--apply", self.jobs[j])

    def test_limpieza_de_ramas_opt_in_solo_en_apply(self):
        self.assertIn("CI_PIN_BUMP_CLEANUP: ${{ vars.CI_PIN_BUMP_CLEANUP }}", self.jobs["apply"])
        for j in ("drift", "plan"):
            self.assertNotIn("CI_PIN_BUMP_CLEANUP", self.jobs[j])

    def test_sin_expresiones_en_run(self):
        runs = [l for l in self.code.splitlines() if "python3 scripts/ci/pin_drift.py" in l]
        self.assertTrue(runs)
        self.assertFalse([l for l in runs if "${{" in l])

    def test_comentario_no_promete_lo_que_no_hace(self):
        self.assertNotIn("corre SIEMPRE el codigo de la rama por defecto", self.wf)

    def test_acciones_fijadas_por_sha(self):
        import re
        for u in re.findall(r"uses:\s*(\S+)", self.code):
            self.assertRegex(u, r"@[0-9a-f]{40}$")

    def test_el_secreto_solo_es_el_token_de_lectura(self):
        self.assertEqual(self.code.count("secrets."), self.code.count("secrets.AIOS_ENGINE_REPO_TOKEN"))


if __name__ == "__main__":
    unittest.main()
