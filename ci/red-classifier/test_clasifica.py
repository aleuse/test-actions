"""Pruebas de ci/red-classifier/clasifica.py (T-08). Sin red: fixtures reales (ci-historico, lectura) + sinteticas."""
import json
import os
import tempfile
import unittest

import clasifica as C

HERE = os.path.dirname(os.path.abspath(__file__))
FX = os.path.join(HERE, "fixtures")


def load(name):
    with open(os.path.join(FX, name)) as f:
        return json.load(f)["jobs"]


class ClasificarJobsReal(unittest.TestCase):
    def setUp(self):
        self.res = C.clasificar_jobs(load("os-44373672452.json"))

    def test_rojo_determinista_real(self):
        # shard 5/8 falla en el intento 1 y vuelve a fallar en el 2 con el mismo sha
        self.assertEqual(self.res["jobs"]["test-integration (shard 5/8)"], "determinista")

    def test_intermitente_real(self):
        # shard 6/8 falla en el intento 1 y pasa en el 2 con el mismo sha
        self.assertEqual(self.res["jobs"]["test-integration (shard 6/8)"], "intermitente")

    def test_veredicto_global_mixto_si_hay_ambos(self):
        self.assertEqual(self.res["veredicto"], "determinista")

    def test_agregadores_fuera(self):
        self.assertNotIn("ci-summary", self.res["jobs"])

    def test_rojo_determinista_api_real(self):
        res = C.clasificar_jobs(load("api-49647372817.json"))
        # el agregado «test / RSpec» se ignora; el shard 1 falla en el rerun (en el intento 1 estaba cancelado)
        self.assertEqual(res["jobs"]["test / RSpec shard 1"], "determinista")
        self.assertEqual(res["veredicto"], "determinista")


class ClasificarSintetico(unittest.TestCase):
    def job(self, a, n, c):
        return {"run_attempt": a, "name": n, "conclusion": c}

    def test_sin_rerun_queda_pendiente(self):
        r = C.clasificar_jobs([self.job(1, "lint", "failure")])
        self.assertEqual(r["veredicto"], "sin_rerun")
        self.assertEqual(r["jobs"]["lint"], "sin_rerun")

    def test_verde_en_primer_intento_no_es_rojo(self):
        r = C.clasificar_jobs([self.job(1, "lint", "success"), self.job(2, "lint", "success")])
        self.assertEqual(r["veredicto"], "verde")
        self.assertEqual(r["jobs"], {})

    def test_cancelado_en_rerun_no_es_intermitente(self):
        r = C.clasificar_jobs([self.job(1, "rspec 1", "failure"), self.job(2, "rspec 1", "cancelled")])
        self.assertEqual(r["jobs"]["rspec 1"], "sin_clasificar")

    def test_cancelado_en_intento1_y_falla_en_rerun_es_determinista(self):
        r = C.clasificar_jobs([self.job(1, "rspec 1", "cancelled"), self.job(2, "rspec 1", "failure")])
        self.assertEqual(r["jobs"]["rspec 1"], "determinista")

    def test_solo_intermitentes_da_intermitente(self):
        r = C.clasificar_jobs([self.job(1, "a", "failure"), self.job(2, "a", "success")])
        self.assertEqual(r["veredicto"], "intermitente")


class ClasificarAgregadoresYIntentos(unittest.TestCase):
    def job(self, a, n, c):
        return {"run_attempt": a, "name": n, "conclusion": c}

    def test_ci_gate_es_agregador_y_no_se_clasifica(self):
        # ci-gate (T-08 api) agrega los shards: si contara como job, un rojo suyo duplicaria el de sus shards
        r = C.clasificar_jobs([self.job(1, "ci-gate", "failure"), self.job(2, "ci-gate", "failure")])
        self.assertEqual(r["veredicto"], "verde")
        self.assertEqual(r["jobs"], {})
        self.assertIn("ci-gate", C.AGREGADORES)

    def test_ci_gate_no_aparece_junto_a_shards(self):
        r = C.clasificar_jobs([self.job(1, "ci-gate", "failure"), self.job(1, "s1", "failure"),
                               self.job(2, "ci-gate", "failure"), self.job(2, "s1", "success")])
        self.assertNotIn("ci-gate", r["jobs"])
        self.assertEqual(r["jobs"]["s1"], "intermitente")

    def test_tres_intentos_falla_en_el_3_es_determinista(self):
        # falla, pasa, falla: con el mismo sha NO es «intermitente a secas»: el ultimo intento sigue rojo
        r = C.clasificar_jobs([self.job(1, "s", "failure"), self.job(2, "s", "success"), self.job(3, "s", "failure")])
        self.assertEqual(r["jobs"]["s"], "determinista")
        self.assertEqual(r["veredicto"], "determinista")

    def test_falla_dos_veces_y_pasa_al_tercero_sigue_determinista(self):
        r = C.clasificar_jobs([self.job(1, "s", "failure"), self.job(2, "s", "failure"), self.job(3, "s", "success")])
        self.assertEqual(r["jobs"]["s"], "determinista")

    def test_falla_1_y_pasan_2_y_3_es_intermitente(self):
        r = C.clasificar_jobs([self.job(1, "s", "failure"), self.job(2, "s", "success"), self.job(3, "s", "success")])
        self.assertEqual(r["jobs"]["s"], "intermitente")

    def test_job_que_solo_existe_en_el_intento_3_se_clasifica(self):
        r = C.clasificar_jobs([self.job(1, "a", "success"), self.job(2, "a", "success"), self.job(3, "b", "failure")])
        self.assertEqual(r["jobs"]["b"], "determinista")

    def test_cancelado_en_2_y_pasa_en_3_tras_fallo_en_1_es_intermitente(self):
        r = C.clasificar_jobs([self.job(1, "s", "failure"), self.job(2, "s", "cancelled"), self.job(3, "s", "success")])
        self.assertEqual(r["jobs"]["s"], "intermitente")


class ClasificarUltimoReintento(unittest.TestCase):
    """D-1: la clase la decide el ULTIMO reintento (reruns[-1]), no «alguno pasó»."""
    def job(self, a, n, c):
        return {"run_attempt": a, "name": n, "conclusion": c}

    def test_fallo_pasa_cancelado_no_es_intermitente(self):
        # intento 1 rojo, 2 verde, 3 cancelado: el ultimo reintento no concluyo => NO es «intermitente»
        r = C.clasificar_jobs([self.job(1, "s", "failure"), self.job(2, "s", "success"), self.job(3, "s", "cancelled")])
        self.assertEqual(r["jobs"]["s"], "sin_clasificar")
        self.assertEqual(r["veredicto"], "sin_clasificar")

    def test_fallo_pasa_pasa_sigue_intermitente(self):
        r = C.clasificar_jobs([self.job(1, "s", "failure"), self.job(2, "s", "success"), self.job(3, "s", "success")])
        self.assertEqual(r["jobs"]["s"], "intermitente")


class DebeClasificar(unittest.TestCase):
    """T-08 ampliado: el clasificador corre con `failure`, y con `success` solo si es un reintento (run_attempt>1) cuyo intento 1 tuvo un job fallido real."""
    def job(self, n, c, a=1):
        return {"run_attempt": a, "name": n, "conclusion": c}

    def test_failure_siempre(self):
        self.assertTrue(C.debe_clasificar("failure", 1, None))
        self.assertTrue(C.debe_clasificar("failure", 3, []))

    def test_success_intento_1_nunca(self):
        self.assertFalse(C.debe_clasificar("success", 1, [self.job("s", "failure")]))

    def test_success_rerun_con_rojo_previo_si(self):
        self.assertTrue(C.debe_clasificar("success", 2, [self.job("s", "failure"), self.job("t", "success")]))

    def test_success_rerun_verde_sin_rojo_previo_no(self):
        # re-run verde sin rojo previo (p. ej. re-ejecucion manual): sin ruido ni coste
        self.assertFalse(C.debe_clasificar("success", 2, [self.job("s", "success"), self.job("t", "success")]))
        self.assertFalse(C.debe_clasificar("success", 2, []))

    def test_success_rerun_cuyo_unico_rojo_previo_es_un_agregador_no(self):
        # ci-gate rojo en el borrador (D-01) no es un job real fallido
        self.assertFalse(C.debe_clasificar("success", 2, [self.job("ci-gate", "failure"), self.job("s", "success")]))
        self.assertFalse(C.debe_clasificar("success", 2, [self.job("ci-summary", "failure")]))

    def test_timed_out_y_startup_failure_cuentan_como_rojo_previo(self):
        self.assertTrue(C.debe_clasificar("success", 2, [self.job("s", "timed_out")]))
        self.assertTrue(C.debe_clasificar("success", 2, [self.job("s", "startup_failure")]))

    def test_cancelado_previo_no_cuenta_como_rojo(self):
        self.assertFalse(C.debe_clasificar("success", 2, [self.job("s", "cancelled")]))

    def test_otras_conclusiones_no(self):
        for c in ("cancelled", "skipped", "neutral", None):
            self.assertFalse(C.debe_clasificar(c, 2, [self.job("s", "failure")]), c)

    def test_solo_cuenta_el_intento_1(self):
        # un rojo del intento 2 no justifica clasificar un success del intento 3 si el 1 fue verde
        jobs = [self.job("s", "success", 1), self.job("s", "failure", 2)]
        self.assertFalse(C.debe_clasificar("success", 3, jobs))

    def test_cli_decide(self):
        import subprocess, sys, json as _j
        d = tempfile.mkdtemp()
        f = os.path.join(d, "j.json")
        with open(f, "w") as fh:
            _j.dump({"jobs": [self.job("s", "failure")]}, fh)
        script = os.path.join(HERE, "clasifica.py")
        run = lambda *a: subprocess.run([sys.executable, script, "decide", *a], capture_output=True, text=True).stdout.strip()
        self.assertEqual(run("success", "2", f), "run=true")
        self.assertEqual(run("success", "1", f), "run=false")
        self.assertEqual(run("failure", "1"), "run=true")
        self.assertEqual(run("cancelled", "2", f), "run=false")


class FormaWorkflow(unittest.TestCase):
    """Forma de ci-red-classifier.yml (sin PyYAML: texto). Sigue siendo no bloqueante, de solo lectura e INERTE por defecto."""
    @classmethod
    def setUpClass(cls):
        with open(os.path.join(HERE, "..", "..", ".github", "workflows", "ci-red-classifier.yml")) as f:
            cls.y = f.read()
        cls.sin_comentarios = "\n".join(l for l in cls.y.splitlines() if not l.lstrip().startswith("#"))

    def test_inerte_por_defecto(self):
        self.assertIn("vars.CI_RED_CLASSIFIER == 'on'", self.sin_comentarios)

    def test_if_del_job_admite_failure_y_success_con_reintento(self):
        ifl = [l for l in self.sin_comentarios.splitlines() if l.strip().startswith("if:") and "CI_RED_CLASSIFIER" in l][0]
        self.assertIn("conclusion == 'failure'", ifl)
        self.assertIn("conclusion == 'success'", ifl)
        self.assertIn("run_attempt > 1", ifl)

    def test_success_se_decide_con_el_intento_1_de_solo_lectura(self):
        self.assertIn("attempts/1/jobs", self.sin_comentarios)
        self.assertIn("clasifica.py decide", self.sin_comentarios)

    def test_pasos_posteriores_condicionados_a_la_decision(self):
        self.assertGreaterEqual(self.sin_comentarios.count("steps.decide.outputs.run == 'true'"), 2)

    def test_solo_lectura_y_no_bloqueante(self):
        self.assertIn("continue-on-error: true", self.sin_comentarios)
        self.assertIn("actions: read", self.sin_comentarios)
        self.assertNotIn("write", self.sin_comentarios)
        self.assertNotRegex(self.sin_comentarios, r"-X\s+(POST|PUT|PATCH|DELETE)|/rerun|gh run rerun")

    def test_ci_gate_sigue_excluido_como_agregador(self):
        self.assertIn("ci-gate", C.AGREGADORES)


class CuarentenaValidacion(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.crit = os.path.join(self.dir, "critical.txt")
        open(self.crit, "w").write("# tests 🔒\nspec/payments/charge_spec.rb\n")

    def q(self, lines):
        p = os.path.join(self.dir, "quarantine.txt")
        with open(p, "w") as f:
            f.write("\n".join(lines) + "\n")
        return p

    def test_entrada_vigente_pasa(self):
        p = self.q(["spec/a_spec.rb, dueño-ana, 2026-12-14, STA-1"])
        ok, errs, vencidas = C.validar_cuarentena(p, self.crit, "2026-12-18")
        self.assertTrue(ok, errs)
        self.assertEqual(vencidas, [])

    def test_caduca_a_los_7_dias_habiles(self):
        # 2026-12-04 (viernes) + 7 dias habiles = 2026-12-15 (martes)
        p = self.q(["spec/a_spec.rb, dueño-ana, 2026-12-04, STA-1"])
        ok, errs, vencidas = C.validar_cuarentena(p, self.crit, "2026-12-16")
        self.assertFalse(ok)
        self.assertEqual(vencidas, ["spec/a_spec.rb"])

    def test_no_entra_un_critico(self):
        p = self.q(["spec/payments/charge_spec.rb, dueño-ana, 2026-12-18, STA-2"])
        ok, errs, _ = C.validar_cuarentena(p, self.crit, "2026-12-18")
        self.assertFalse(ok)
        self.assertTrue(any("critico" in e for e in errs))

    def test_tope_de_5_por_test(self):
        lines = [f"spec/t{i}_spec.rb, dueño-ana, 2026-12-18, STA-{i}" for i in range(6)]
        ok, errs, _ = C.validar_cuarentena(self.q(lines), self.crit, "2026-12-18")
        self.assertFalse(ok)
        self.assertTrue(any("tope" in e for e in errs))

    def test_campos_obligatorios(self):
        ok, errs, _ = C.validar_cuarentena(self.q(["spec/a_spec.rb, dueño-ana"]), self.crit, "2026-12-18")
        self.assertFalse(ok)

    def test_mismo_test_cuenta_una_vez(self):
        lines = ["spec/a_spec.rb, dueño-ana, 2026-12-18, STA-1", "spec/a_spec.rb, dueño-ana, 2026-12-18, STA-2"]
        ok, errs, _ = C.validar_cuarentena(self.q(lines), self.crit, "2026-12-18")
        self.assertTrue(ok, errs)


class Tests(unittest.TestCase):
    def test_dias_habiles(self):
        self.assertEqual(C.sumar_dias_habiles("2026-12-04", 7), "2026-12-15")


if __name__ == "__main__":
    unittest.main()
