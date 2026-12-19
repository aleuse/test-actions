"""Pruebas de T-12 (api). `python3 -I -m unittest discover -s ci/guards` (desde la raíz del repo; sin red ni BD)."""
import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import engine  # noqa: E402
import rules  # noqa: E402

FIX = os.path.join(HERE, "fixtures")
os.environ["GUARDS_NO_FETCH"] = "1"  # las pruebas no tocan la red; la prueba de fetch lo quita a propósito
BY_ID = dict((g.id, g) for g in rules.GUARDS)


def fixture_cases():
    for fn in sorted(os.listdir(FIX)):
        gid, kind, _ = fn.split("__", 2)
        yield gid, kind, fn


class FixtureTests(unittest.TestCase):
    """Fixtures positivos (≥3 mutaciones de sintaxis por guarda) y negativos (≥3 por guarda en total con los reales)."""

    def rel_for(self, g):
        return "spec/fixtures_check_spec.rb"

    def test_every_guard_has_three_positives_and_a_negative(self):
        for g in rules.GUARDS:
            pos = [f for (i, k, f) in fixture_cases() if i == g.id and k == "pos"]
            neg = [f for (i, k, f) in fixture_cases() if i == g.id and k == "neg"]
            self.assertGreaterEqual(len(pos), 3, "%s: faltan mutaciones positivas" % g.id)
            self.assertGreaterEqual(len(neg), 1, "%s: falta fixture negativo" % g.id)

    def test_positive_and_negative_fixtures(self):
        for gid, kind, fn in fixture_cases():
            g = BY_ID[gid]
            with open(os.path.join(FIX, fn), encoding="utf-8") as f:
                text = f.read()
            hits = g.count(text, self.rel_for(g))
            if kind == "pos":
                self.assertGreaterEqual(len(hits), 1, "%s debería detectar %s" % (gid, fn))
            else:
                self.assertEqual(hits, [], "%s NO debería detectar %s (líneas %s)" % (gid, fn, hits))

    def test_scope(self):
        r1 = BY_ID["R1"].scope
        self.assertTrue(r1("spec/models/user_spec.rb"))
        self.assertTrue(r1("spec/support/helpers.rb"))
        self.assertFalse(r1("app/models/user.rb"))
        self.assertFalse(r1("lib/tasks/x.rb"))
        r3 = BY_ID["R3"].scope
        self.assertTrue(r3("spec/models/user_spec.rb"))
        self.assertFalse(r3("spec/support/database_cleaner.rb"))
        self.assertFalse(r3("spec/rails_helper.rb"))


def _write(path, text, mode="w"):
    with open(path, mode, encoding="utf-8") as f:
        f.write(text)


def sh(cwd, *args):
    subprocess.run(args, cwd=cwd, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


class RatchetTests(unittest.TestCase):
    """Repo git real y efímero (sin mocks): el ratchet mide base vs árbol, archivo por archivo."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="guards-test-")
        sh(self.d, "git", "init", "-q", "-b", "develop")
        sh(self.d, "git", "config", "user.email", "t@t")
        sh(self.d, "git", "config", "user.name", "t")
        self.put("spec/old_spec.rb", "it 'x' do\n  sleep 1\nend\n")
        self.put("spec/clean_spec.rb", "it 'y' do\n  expect(1).to eq(1)\nend\n")
        self.put("app/model.rb", "x = 1\n")
        sh(self.d, "git", "add", "-A")
        sh(self.d, "git", "commit", "-q", "-m", "base")
        sh(self.d, "git", "update-ref", "refs/remotes/origin/develop", "HEAD")
        sh(self.d, "git", "checkout", "-q", "-b", "feature")

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def put(self, rel, text):
        p = os.path.join(self.d, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)

    def commit(self):
        sh(self.d, "git", "add", "-A")
        sh(self.d, "git", "commit", "-q", "-m", "c")

    def run_check(self, base=None):
        out = io.StringIO()
        rc = engine.check(self.d, rules.GUARDS, rules.DEFAULT_REF, base, out)
        return rc, out.getvalue()

    def test_no_changes_is_green_even_with_existing_violations(self):
        rc, out = self.run_check()
        self.assertEqual(rc, 0, out)

    def test_touching_a_file_with_existing_violation_without_adding_is_green(self):
        self.put("spec/old_spec.rb", "it 'x' do\n  sleep 1\n  expect(2).to eq(2)\nend\n")
        self.commit()
        rc, out = self.run_check()
        self.assertEqual(rc, 0, out)

    def test_adding_violation_to_existing_file_fails(self):
        self.put("spec/clean_spec.rb", "it 'y' do\n  sleep 2\nend\n")
        self.commit()
        rc, out = self.run_check()
        self.assertEqual(rc, 1, out)
        self.assertIn("GUARDA R1", out)
        self.assertIn("spec/clean_spec.rb", out)

    def test_adding_second_violation_in_file_that_already_had_one_fails(self):
        self.put("spec/old_spec.rb", "it 'x' do\n  sleep 1\n  sleep 3\nend\n")
        rc, out = self.run_check()  # sin commit
        self.assertEqual(rc, 1, out)

    def test_removal_is_accepted_and_does_not_offset_other_files(self):
        self.put("spec/old_spec.rb", "it 'x' do\nend\n")
        self.put("spec/clean_spec.rb", "it 'y' do\n  sleep 2\nend\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 1, "bajar en un archivo no compensa subir en otro: " + out)

    def test_removal_alone_is_green(self):
        self.put("spec/old_spec.rb", "it 'x' do\nend\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 0, out)

    def test_untracked_new_file_with_violation_fails(self):
        self.put("spec/new_spec.rb", "it 'z' do\n  ENV['A'] = '1'\nend\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 1, out)
        self.assertIn("R6", out)

    def test_new_file_without_violation_is_green(self):
        self.put("spec/new_spec.rb", "it 'z' do\n  expect(1).to eq(1)\nend\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 0, out)

    def test_rename_keeps_existing_violations_green(self):
        sh(self.d, "git", "mv", "spec/old_spec.rb", "spec/moved_spec.rb")
        self.commit()
        rc, out = self.run_check()
        self.assertEqual(rc, 0, out)

    def test_rename_plus_new_violation_fails(self):
        sh(self.d, "git", "mv", "spec/old_spec.rb", "spec/moved_spec.rb")
        self.put("spec/moved_spec.rb", "it 'x' do\n  sleep 1\n  sleep 9\nend\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 1, out)

    def test_out_of_scope_file_is_ignored(self):
        self.put("app/model.rb", "sleep 5\nTime.now\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 0, out)

    def test_guard_ok_escape_with_reason_passes_but_bare_marker_does_not(self):
        self.put("spec/a_spec.rb", "# guard-ok: poll of a real external process\nsleep 1\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 0, out)
        for i, bad in enumerate(["sleep 1 # guard-ok:", "sleep 1 # guard-ok: ab", "sleep 1 # guard-ok: ........",
                                 "sleep 1 # guard-ok: xxxxxxx", "sleep 1 # guard-ok: aa bb cc", "sleep 1 # guard-ok: ok ok ok",
                                 "sleep 1 # guard-ok: the the the the"]):
            self.put("spec/b%d_spec.rb" % i, bad + "\n")
            rc, out = self.run_check()
            self.assertEqual(rc, 1, bad + " no debería ser un motivo: " + out)
            os.remove(os.path.join(self.d, "spec/b%d_spec.rb" % i))

    def test_justified_truncation_passes_unjustified_fails(self):
        self.put("spec/t_spec.rb", "# :truncation, because the threads need committed rows\nRSpec.describe X, :truncation do\nend\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 0, out)
        self.put("spec/u_spec.rb", "RSpec.describe Y, :truncation do\nend\n")
        rc, out = self.run_check()
        self.assertEqual(rc, 1, out)
        self.assertIn("R3", out)

    def test_unresolvable_base_is_environment_error_via_main(self):
        rc = engine.main(["check", "--repo", self.d, "--base", "no-existe-esta-ref"], rules.GUARDS, rules.DEFAULT_REF)
        self.assertEqual(rc, 2)

    def test_explicit_base_flag_and_env(self):
        self.put("spec/clean_spec.rb", "it 'y' do\n  sleep 2\nend\n")
        self.commit()
        head = subprocess.check_output(["git", "-C", self.d, "rev-parse", "HEAD"]).decode().strip()
        rc, _ = self.run_check(base=head)  # contra sí mismo: nada nuevo
        self.assertEqual(rc, 0)

    def test_measure_counts_current_tree(self):
        totals, per_file = engine.measure(self.d, rules.GUARDS)
        self.assertEqual(totals["R1"], 1)
        self.assertEqual(per_file["R1"], {"spec/old_spec.rb": 1})


class MaskCostTests(unittest.TestCase):
    """(3) El enmascarado es lineal en la longitud de la línea y nunca cuelga el gate."""

    def timed(self, text, lang):
        import time
        t0 = time.time()
        out = engine.mask(text, lang)
        return time.time() - t0, out

    def test_long_lines_with_many_slashes_are_linear(self):
        for lang, unit in (("js", "a / b; "), ("rb", "a / b; "), ("js", "x = /ab+/.test(s); "), ("rb", "x = s =~ /ab+/; ")):
            dt, out = self.timed(unit * 2700, lang)   # ~19 KB: justo bajo el tope, el peor caso que sí se tokeniza
            self.assertLess(dt, 1.0, "%s %r: %.2f s" % (lang, unit, dt))
            self.assertEqual(len(out), len(unit * 2700))

    def test_line_over_the_cap_is_not_tokenized_and_warns(self):
        for lang in ("js", "rb"):
            del engine.MASK_NOTES[:]
            text = ("a / b; " * 8000) + "\n"          # ~56 KB
            dt, out = self.timed(text, lang)
            self.assertLess(dt, 1.0, "%s: %.2f s" % (lang, dt))
            self.assertEqual(out, text)                # enmascaramiento mínimo: tal cual
            self.assertTrue(engine.MASK_NOTES, "debe avisar")

    def test_a_giant_file_is_left_alone(self):
        del engine.MASK_NOTES[:]
        big = "x = 1\n" * 600000
        self.assertEqual(engine.mask(big, "rb"), big)
        self.assertTrue(engine.MASK_NOTES)

    def test_templates_with_expressions_keep_code_and_mask_text(self):
        m = engine.mask("const a = `x ${y} waitForTimeout(1)`; go(); const b = `z${w}`;\n", "js")
        self.assertIn("go();", m)
        self.assertIn("${y}", m)
        self.assertNotIn("waitForTimeout", m)

    def test_ruby_interpolation_kept_in_heredoc_and_percent_literals(self):
        m = engine.mask("x = <<~S\n  text sleep 9 #{Time.now} \"sleep 8\"\nS\ny = %Q(a sleep 7 #{sleep 1})\n", "rb")
        self.assertIn("Time.now", m)
        self.assertNotIn("sleep 9", m)
        self.assertNotIn("sleep 8", m)
        self.assertNotIn("sleep 7", m)
        self.assertIn("sleep 1", m)


class ReasonTests(unittest.TestCase):
    def test_reason_ok_table(self):
        ok = engine.reason_ok
        self.assertTrue(ok("poll of a real external process", 3))
        self.assertTrue(ok("necesita filas confirmadas por hilo", 3))
        for bad in ["", "ab", "........", "xxxxxxx", "xx yy zz", "ok ok ok", "aaa bbb ccc", "the the the", "guard ok reason",
                    "una dos"]:
            self.assertFalse(ok(bad, 3), bad)
        self.assertFalse(ok("only two", 3))

    def test_mask_blanks_comments_and_strings_keeps_interpolation(self):
        t = 'a = "sleep 2 #{Time.now} x" # sleep 3\nb = \'Time.now\'\nsleep 1\n'
        m = engine.mask(t, "rb")
        self.assertEqual(len(m), len(t))
        self.assertEqual(m.count("\n"), t.count("\n"))
        self.assertIn("Time.now", m.split("\n")[0])      # interpolación = código
        self.assertNotIn("sleep 2", m)                   # contenido de cadena
        self.assertNotIn("sleep 3", m)                   # comentario
        self.assertNotIn("Time.now", m.split("\n")[1])
        self.assertIn("sleep 1", m)
        js = engine.mask("const a = `x ${vi.fn()} y` // vi.fn()\nfoo(\"vi.fn()\")\n/* vi.fn() */ bar()\n", "js")
        self.assertEqual(js.count("vi.fn()"), 1)


class PerformanceTests(unittest.TestCase):
    def test_r6_is_not_cubic_in_the_number_of_assignments(self):
        import time
        body = "RSpec.describe Foo do\n" + "".join('  it "n%d" do\n    ENV["K%d"] = "1"\n  end\n' % (i, i) for i in range(600)) + "end\n"
        t0 = time.time()
        hits = BY_ID["R6"].count(body, "spec/x_spec.rb")
        dt = time.time() - t0
        self.assertEqual(len(hits), 600)
        self.assertLess(dt, 2.0, "R6 tardó %.1f s con 600 asignaciones" % dt)


class WarnModeTests(unittest.TestCase):
    def test_warn_guard_prints_but_does_not_fail(self):
        d = tempfile.mkdtemp(prefix="guards-warn-")
        try:
            sh(d, "git", "init", "-q", "-b", "develop")
            sh(d, "git", "config", "user.email", "t@t"); sh(d, "git", "config", "user.name", "t")
            os.makedirs(os.path.join(d, "spec"))
            _write(os.path.join(d, "spec/a_spec.rb"), "x = 1\n", "w")
            sh(d, "git", "add", "-A"); sh(d, "git", "commit", "-q", "-m", "b")
            sh(d, "git", "update-ref", "refs/remotes/origin/develop", "HEAD")
            _write(os.path.join(d, "spec/a_spec.rb"), "sleep 2\n", "w")
            warn = [engine.Guard(g.id, g.cat, g.desc, g.scope, g.count, "warn" if g.id == "R1" else "block") for g in rules.GUARDS]
            out = io.StringIO()
            rc = engine.check(d, warn, rules.DEFAULT_REF, None, out)
            self.assertEqual(rc, 0, out.getvalue())
            self.assertIn("AVISO GUARDA R1", out.getvalue())
            out = io.StringIO()
            self.assertEqual(engine.check(d, rules.GUARDS, rules.DEFAULT_REF, None, out), 1)
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def test_modes_have_a_single_config_point(self):
        self.assertEqual(set(rules.MODES), set(g.id for g in rules.GUARDS))
        for g in rules.GUARDS:
            self.assertEqual(g.mode, rules.MODES[g.id])
            self.assertIn(g.mode, ("block", "warn"))


class FreshBaseTests(unittest.TestCase):
    """N4: origin/<base> obsoleta daría falsos rojos con lo que develop ya trae: se hace fetch de SOLO esa rama."""

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="guards-fetch-")
        self.bare = os.path.join(self.root, "remote.git")
        self.w = os.path.join(self.root, "work")
        self.o = os.path.join(self.root, "other")
        sh(self.root, "git", "init", "-q", "--bare", "-b", "develop", self.bare)
        for d in (self.w, self.o):
            sh(self.root, "git", "clone", "-q", self.bare, d)
            sh(d, "git", "config", "user.email", "t@t"); sh(d, "git", "config", "user.name", "t")
        os.makedirs(os.path.join(self.w, "spec"))
        _write(os.path.join(self.w, "spec/a_spec.rb"), "x = 1\n", "w")
        sh(self.w, "git", "add", "-A"); sh(self.w, "git", "commit", "-q", "-m", "base"); sh(self.w, "git", "push", "-q", "origin", "develop")
        sh(self.o, "git", "pull", "-q", "origin", "develop")
        sh(self.w, "git", "checkout", "-q", "-b", "feature")
        # otro desarrollador mete un sleep en develop; mi rama lo trae por un ref lateral (origin/develop local queda vieja)
        os.makedirs(os.path.join(self.o, "spec"), exist_ok=True)
        _write(os.path.join(self.o, "spec/b_spec.rb"), "sleep 1\n", "w")
        sh(self.o, "git", "add", "-A"); sh(self.o, "git", "commit", "-q", "-m", "dev"); sh(self.o, "git", "push", "-q", "origin", "develop")
        sh(self.w, "git", "fetch", "-q", self.bare, "develop:refs/side/dev")  # por ruta: no actualiza origin/develop
        sh(self.w, "git", "merge", "-q", "--no-edit", "refs/side/dev")

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def test_stale_origin_without_fetch_gives_false_red_and_fetch_fixes_it(self):
        os.environ["GUARDS_NO_FETCH"] = "1"
        out = io.StringIO()
        self.assertEqual(engine.check(self.w, rules.GUARDS, rules.DEFAULT_REF, None, out), 1, "sin fetch: falso rojo esperado")
        del os.environ["GUARDS_NO_FETCH"]
        try:
            out = io.StringIO()
            self.assertEqual(engine.check(self.w, rules.GUARDS, rules.DEFAULT_REF, None, out), 0, out.getvalue())
        finally:
            os.environ["GUARDS_NO_FETCH"] = "1"

    def test_fetch_failure_warns_and_continues(self):
        sh(self.w, "git", "remote", "set-url", "origin", os.path.join(self.root, "no-existe.git"))
        del os.environ["GUARDS_NO_FETCH"]
        err = io.StringIO()
        try:
            engine.refresh_base(self.w, "origin/develop", err)
        finally:
            os.environ["GUARDS_NO_FETCH"] = "1"
        self.assertIn("AVISO guardas: no pude actualizar origin/develop", err.getvalue())


class BaseRulesTests(unittest.TestCase):
    """N2: las reglas de la BASE mandan; una rama que las afloje no se las salta."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="guards-baserules-")
        sh(self.d, "git", "init", "-q", "-b", "develop")
        sh(self.d, "git", "config", "user.email", "t@t"); sh(self.d, "git", "config", "user.name", "t")
        os.makedirs(os.path.join(self.d, "ci/guards")); os.makedirs(os.path.join(self.d, "spec"))
        for f in ("engine.py", "rules.py"):
            shutil.copy(os.path.join(HERE, f), os.path.join(self.d, "ci/guards", f))
        _write(os.path.join(self.d, "spec/a_spec.rb"), "x = 1\n", "w")
        sh(self.d, "git", "add", "-A"); sh(self.d, "git", "commit", "-q", "-m", "base")
        sh(self.d, "git", "update-ref", "refs/remotes/origin/develop", "HEAD")
        sh(self.d, "git", "checkout", "-q", "-b", "feature")

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def run_rules(self):
        env = dict(os.environ, GUARDS_NO_FETCH="1")
        p = subprocess.run([sys.executable, "-I", os.path.join(self.d, "ci/guards/rules.py"), "check", "--repo", self.d],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
        return p.returncode, p.stdout.decode()

    def test_branch_that_loosens_rules_still_fails_with_base_rules(self):
        p = os.path.join(self.d, "ci/guards/rules.py")
        with open(p) as _f:
            t = _f.read()
        assert "R1_RX = " in t
        _write(p, t.replace('R1_RX = r"', 'R1_RX = r"(?!)', 1))   # la rama deja de ver sleep
        _write(os.path.join(self.d, "spec/a_spec.rb"), "x = 1\nsleep 2\n", "w")
        rc, out = self.run_rules()
        self.assertEqual(rc, 1, out)
        self.assertIn("[reglas de la BASE", out)
        self.assertIn("GUARDA R1", out)
        self.assertIn("[reglas de la RAMA", out)

    def test_untouched_rules_run_once_from_base(self):
        _write(os.path.join(self.d, "spec/a_spec.rb"), "x = 2\n", "w")
        rc, out = self.run_rules()
        self.assertEqual(rc, 0, out)
        self.assertIn("[reglas de la BASE", out)
        self.assertNotIn("[reglas de la RAMA", out)

    def test_branch_edit_of_rules_runs_both_and_branch_violation_of_its_own_rule_fails(self):
        p = os.path.join(self.d, "ci/guards/rules.py")
        _write(p, "\n# comentario nuevo\n", "a")
        rc, out = self.run_rules()
        self.assertEqual(rc, 0, out)
        self.assertIn("[reglas de la RAMA", out)
        _write(os.path.join(self.d, "spec/a_spec.rb"), "sleep 2\n", "w")
        rc, out = self.run_rules()
        self.assertEqual(rc, 1, out)

    def test_base_without_guards_runs_branch_rules_only(self):
        sh(self.d, "git", "rm", "-rq", "ci")
        sh(self.d, "git", "commit", "-q", "-m", "sin guardas")
        sh(self.d, "git", "update-ref", "refs/remotes/origin/develop", "HEAD")
        for f in ("engine.py", "rules.py"):
            os.makedirs(os.path.join(self.d, "ci/guards"), exist_ok=True)
            shutil.copy(os.path.join(HERE, f), os.path.join(self.d, "ci/guards", f))
        _write(os.path.join(self.d, "spec/a_spec.rb"), "sleep 2\n", "w")
        rc, out = self.run_rules()
        self.assertEqual(rc, 1, out)
        self.assertNotIn("[reglas de la BASE", out)


class WorkflowTests(unittest.TestCase):
    """El workflow queda inerte sin CI_GUARDS=on y solo usa variables conocidas (equivalente de ALLOWED_VARS)."""

    WF = os.path.join(HERE, "..", "..", ".github", "workflows", "ci-guards.yml")
    ALLOWED_VARS = {"CI_GUARDS"}

    def test_off_by_default_and_only_known_vars(self):
        import re
        with open(self.WF, encoding="utf-8") as f:
            text = f.read()
        used = set(re.findall(r"vars\.(\w+)", text))
        self.assertEqual(used, self.ALLOWED_VARS)
        self.assertIn("if: vars.CI_GUARDS == 'on'", text)
        self.assertNotIn("secrets.", text)
        self.assertIn("contents: read", text)
        # N8: el nombre de la rama base no se interpola en el shell: llega por env
        for line in text.splitlines():
            if line.strip().startswith(("run:", "python3", "git ")):
                self.assertNotIn("${{", line, "contexto interpolado en un comando: " + line)
        self.assertIn("BASE_REF: ${{ github.base_ref }}", text)
        self.assertIn("git archive", text)  # las reglas de la base se ejecutan desde la base
        # M1: el paso de la base va ANTES de cualquier código del PR (unittest incluido)
        self.assertLess(text.index("git archive"), text.index("unittest discover"))
        self.assertLess(text.index("git archive"), text.index("ci/guards/rules.py check --base"))


if __name__ == "__main__":
    unittest.main()
