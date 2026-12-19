"""Contraste con un ORÁCULO real sobre los fixtures (no sobre todo el repo): la lógica del enmascarado no puede regresar a
ocultar código con clave de regla. Se omite si falta la herramienta (CI sin ruby/typescript): la corrida completa sobre
el repo entero es manual: `python3 -I ci/guards/oracle/compare.py` (ver oracle/README.md)."""
import os
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "oracle"))
FIX = os.path.join(HERE, "fixtures")
LANG = "rb"


@unittest.skipUnless(shutil.which("ruby"), "falta ruby")
class OracleContrastTests(unittest.TestCase):
    def test_no_fixture_hides_rule_code_that_the_oracle_sees(self):
        import compare
        root = os.path.abspath(os.path.join(HERE, "..", ".."))
        if LANG == "js" and not os.path.exists(os.path.join(root, "node_modules", "typescript")):
            self.skipTest("falta node_modules/typescript")
        tmp = tempfile.mkdtemp(prefix="guards-oracle-fx-")
        try:
            files = []
            for fn in sorted(os.listdir(FIX)):
                if not fn.endswith(".fixture"):
                    continue
                name = fn[: -len(".fixture")]
                if LANG == "rb" and not name.endswith(".rb"):
                    continue
                if LANG == "js" and not name.endswith((".ts", ".tsx")):
                    continue
                shutil.copy(os.path.join(FIX, fn), os.path.join(tmp, name))
                files.append(name)
            self.assertGreater(len(files), 10)
            r = compare.compare(tmp, files, LANG, ts_root=root)
            self.assertEqual(r["hidden"], {}, "el enmascarado oculta código con clave que el oráculo ve: %r" % r["hidden"])
        finally:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
