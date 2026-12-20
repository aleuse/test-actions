#!/usr/bin/env python3
"""Clasificador de rojos (T-08) y validador de cuarentena temporal.

Solo lectura: no escribe en el repo, no llama a la API de GitHub (los datos de jobs llegan en un fichero JSON).
Uso:
  clasifica.py jobs <fichero.json>                       -> JSON con el veredicto por job (intento 1 frente a rerun)
  clasifica.py tests <dir>                                -> JSON con el veredicto por TEST (JUnit de O-01: vitest y Playwright), ver clasificar_tests
  clasifica.py decide <conclusion> <run_attempt> [<jobs-intento-1.json>]  -> `run=true|false` (¿clasificar este run? ver debe_clasificar)
  clasifica.py cuarentena <ci/quarantine.txt> --critical <ci/critical.txt> [--hoy AAAA-MM-DD] [--base <quarantine.txt de la rama base>]
                                                         -> exit 0 si todo vigente; 1 si hay error o entrada vencida; 2 si un argumento/fichero es inutilizable
                                                         (--base vacio o inexistente, fichero ausente, --hoy invalido). Si la base no tiene el fichero, pasa uno VACIO.

Clasificacion (mismo sha, primer intento frente al siguiente):
  determinista     falla en el rerun (con el mismo sha; el intento 1 pudo estar cancelado)
  intermitente     falla en el intento 1 y pasa en el rerun
  sin_clasificar   el rerun no concluyo (cancelado, omitido...)
  sin_rerun        no hay rerun del job
Veredicto global: determinista si hay alguno; si no intermitente si todos lo son; verde si no hay fallos.

Cuarentena (METODOLOGIA-CICD §4.2): linea `test, dueño, AAAA-MM-DD, issue`; <= 7 dias habiles desde la fecha;
<= 5 tests distintos; nunca un test critico (🔒). Los dias habiles ignoran festivos (politica, no verificacion).
"""
import datetime as dt
import json
import os
import re
import sys
import unicodedata
import xml.etree.ElementTree as ET

# Agregadores (no son jobs reales): `ci-gate` y `Test` (suma de los 3 shards de vitest); los demas nombres son de api/os.
AGREGADORES = {"ci-summary", "ci-gate", "Test", "test / RSpec", "test / Reintento de shards", "Reintento de shards"}
FALLO = {"failure", "timed_out", "startup_failure"}
TOPE_CUARENTENA = 5
DIAS_CUARENTENA = 7


def clasificar_jobs(jobs):
    """jobs: lista de {run_attempt, name, conclusion}. Devuelve {veredicto, jobs: {name: clase}}."""
    if isinstance(jobs, dict):
        jobs = jobs.get("jobs", [])
    intentos = sorted({j["run_attempt"] for j in jobs})
    if not intentos:
        return {"veredicto": "verde", "jobs": {}}
    # conclusion de cada job por intento (todos los intentos, no solo el 1 y el 2)
    por_job = {}
    for j in jobs:
        if j["name"] in AGREGADORES:
            continue
        por_job.setdefault(j["name"], {})[j["run_attempt"]] = j["conclusion"]
    if len(intentos) < 2:
        fallidos = [n for n, h in por_job.items() if h.get(intentos[0]) in FALLO]
        return {"veredicto": "verde" if not fallidos else "sin_rerun",
                "jobs": {n: "sin_rerun" for n in fallidos}}
    clases = {}
    for n, hist in por_job.items():
        c1 = hist.get(intentos[0])
        reruns = [hist[i] for i in intentos[1:] if i in hist]
        if not reruns:
            if c1 in FALLO:
                clases[n] = "sin_rerun"
        elif any(c in FALLO for c in reruns):
            # rojo que se repite con el mismo sha en CUALQUIER reintento (aunque en el intento 1 el job estuviera cancelado,
            # o pase en un reintento intermedio y vuelva a fallar en uno posterior)
            clases[n] = "determinista"
        elif reruns[-1] == "success" and c1 in FALLO:
            # el ULTIMO reintento decide (fallo, pasa, cancelado => sin_clasificar, no «intermitente»)
            clases[n] = "intermitente"
        elif c1 in FALLO:
            clases[n] = "sin_clasificar"
    if not clases:
        return {"veredicto": "verde", "jobs": {}}
    valores = set(clases.values())
    if "determinista" in valores:
        veredicto = "determinista"
    elif valores == {"intermitente"}:
        veredicto = "intermitente"
    elif valores == {"sin_rerun"}:
        veredicto = "sin_rerun"
    else:
        veredicto = "sin_clasificar"
    return {"veredicto": veredicto, "jobs": clases}


def _leer_junit(path):
    """Devuelve {id_test: "failure"|"success"} de un JUnit (vitest o Playwright). id = classname::name. `skipped` no cuenta.
    Un XML ilegible o con DOCTYPE/ENTITY lanza ValueError: nunca se traga un rojo como «verde» ni se expanden entidades."""
    with open(path, "rb") as f:
        data = f.read()
    if re.search(rb"<!(DOCTYPE|ENTITY)", data, re.I):
        raise ValueError(f"{path}: DOCTYPE/ENTITY no permitidos en un JUnit")
    try:
        raiz = ET.fromstring(data)
    except ET.ParseError as e:
        raise ValueError(f"{path}: JUnit ilegible ({e})") from e
    res = {}
    for tc in raiz.iter("testcase"):
        if tc.find("skipped") is not None:
            continue
        tid = f"{tc.get('classname', '')}::{tc.get('name', '')}"
        rojo = tc.find("failure") is not None or tc.find("error") is not None
        res[tid] = "failure" if (rojo or res.get(tid) == "failure") else "success"
    return res


def clasificar_tests(directorio):
    """Clasificacion por TEST. `directorio/intento-N/**/*.xml` (N = run_attempt): mismas clases que clasificar_jobs (determinista,
    intermitente, sin_rerun, sin_clasificar). Un test que no aparece en un intento (otro shard, o job que no corrio) no tiene resultado ahi.
    Limite conocido: un test que Playwright reintenta DENTRO de un intento (`--retries=1`) y acaba verde no se ve como rojo en el JUnit."""
    jobs = []
    if os.path.isdir(directorio):
        for entrada in sorted(os.listdir(directorio)):
            m = re.fullmatch(r"intento-(\d+)", entrada)
            ruta = os.path.join(directorio, entrada)
            if not m or not os.path.isdir(ruta):
                continue
            intento = int(m.group(1))
            vistos = {}
            for raiz, _dirs, ficheros in sorted(os.walk(ruta)):
                for nombre in sorted(ficheros):
                    if nombre.endswith(".xml"):
                        for tid, c in _leer_junit(os.path.join(raiz, nombre)).items():
                            # el mismo test en varios ficheros del intento: un rojo en cualquiera es rojo
                            vistos[tid] = "failure" if "failure" in (vistos.get(tid), c) else "success"
            jobs += [{"run_attempt": intento, "name": t, "conclusion": c} for t, c in vistos.items()]
    res = clasificar_jobs(jobs)
    return {"veredicto": res["veredicto"], "tests": res["jobs"]}


def debe_clasificar(conclusion, run_attempt, jobs_intento1):
    """¿Corre el clasificador para este run? `failure` siempre (comportamiento original). `success` solo si es un reintento
    (run_attempt > 1) cuyo intento 1 tuvo algun job real fallido (los agregadores no cuentan: ci-gate rojo en un borrador no es un rojo
    de un shard): asi el intermitente PURO (rojo en el intento 1, verde despues) emite veredicto, sin ruido en re-runs verdes sin rojo previo."""
    if conclusion == "failure":
        return True
    if conclusion != "success" or int(run_attempt or 1) <= 1:
        return False
    if isinstance(jobs_intento1, dict):
        jobs_intento1 = jobs_intento1.get("jobs", [])
    return any(j.get("run_attempt", 1) == 1 and j.get("name") not in AGREGADORES and j.get("conclusion") in FALLO
               for j in (jobs_intento1 or []))


def sumar_dias_habiles(fecha, n):
    d = dt.date.fromisoformat(fecha)
    while n > 0:
        d += dt.timedelta(days=1)
        if d.weekday() < 5:
            n -= 1
    return d.isoformat()


# ==== BLOQUE CANONICO DE CUARENTENA (NB-2..NB-5): identico en front, api y os salvo la UNICA linea POLITICA_OS ====
POLITICA_OS = False   # os (nombres `crate::prueba`): True = sin comodines ni espacios, criticos por segmento sin distinguir mayusculas, lista de criticos no vacia


class ErrorDeUso(Exception):
    """Argumento o fichero de entrada inutilizable (vacio, inexistente, fecha de hoy invalida): el CLI lo traduce a un mensaje claro y exit 2."""


RE_FECHA = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")


def parsear_fecha(texto):
    """Solo `AAAA-MM-DD` (ASCII, con ceros): rechaza `20261201`, `2026-W50-1`, digitos no ASCII... que `fromisoformat` acepta segun la version de Python.
    Devuelve `datetime.date`; las fechas se comparan siempre como `date`, nunca como cadena. Lanza ValueError."""
    if not RE_FECHA.fullmatch(texto):
        raise ValueError(f"se exige AAAA-MM-DD: '{texto}'")
    return dt.date.fromisoformat(texto)


def normalizar_nombre(texto):
    """FORMA CANONICA de un nombre de test (la usan la cuarentena, su base y la lista de criticos): strip + NFC. Rechaza (ValueError) un nombre vacio
    o con caracteres no imprimibles (control, BOM, zero-width, NBSP, bidi...): evadirian la comparacion con los criticos."""
    nombre = unicodedata.normalize("NFC", texto.strip())
    if not nombre:
        raise ValueError("nombre vacio")
    malos = sorted({f"U+{ord(c):04X}" for c in nombre if not c.isprintable()})
    if malos:
        raise ValueError("caracter no imprimible en el nombre (" + ", ".join(malos) + ")")
    return nombre


def _leer_texto(path, que):
    """Lineas de un fichero de entrada en UTF-8 (tolera el BOM del fichero: utf-8-sig). Inexistente/vacio/ilegible => ErrorDeUso."""
    if not path:
        raise ErrorDeUso(f"{que}: ruta vacia")
    try:
        with open(path, encoding="utf-8-sig") as f:
            return f.read().splitlines()
    except FileNotFoundError:
        raise ErrorDeUso(f"{que}: no existe '{path}' (si aun no hay fichero en la base, pasa un fichero VACIO)")
    except (OSError, UnicodeDecodeError) as e:
        raise ErrorDeUso(f"{que}: no se puede leer '{path}' como UTF-8 ({e})")


def _leer_criticos(path, errs):
    """Conjunto de criticos en forma canonica. Una linea sucia es un error (la lista falla cerrado, no se ignora)."""
    criticos = set()
    try:
        lineas = _leer_texto(path, "criticos")
    except ErrorDeUso as e:
        errs.append(f"no existe la lista de criticos: {path}" if "no existe" in str(e) else f"lista de criticos ilegible: {e}")
        return criticos
    for num, linea in enumerate(lineas, 1):
        linea = linea.strip()
        if not linea or linea.startswith("#"):
            continue
        try:
            criticos.add(normalizar_nombre(linea))
        except ValueError as e:
            errs.append(f"criticos linea {num}: {e}")
    if POLITICA_OS and not criticos and not errs:
        errs.append(f"la lista de criticos esta vacia ({path}): politica = no se admite cuarentena sin lista de criticos explicita")
    return criticos


def _es_critico(test, criticos):
    if not POLITICA_OS:
        return test in criticos
    # os: coincidencia por segmento (`::`), sin distinguir mayusculas: el test es el critico, cuelga de el, o es un modulo que lo contiene
    t = test.lower().rstrip(":")
    for c in criticos:
        c = c.lower().rstrip(":")
        if t == c or t.startswith(c + "::") or c.startswith(t + "::"):
            return True
    return False


def _leer_cuarentena(path, errs, etiqueta=""):
    """Lee `test, dueño, fecha, issue`. Devuelve ({test: fecha (date) mas antigua}, [(num, test)]): un test repetido manda por su fecha MAS ANTIGUA
    (añadir una linea nueva no renueva) y se valida cada linea contra los criticos."""
    tests, lineas = {}, []
    for num, linea in enumerate(_leer_texto(path, (etiqueta or "cuarentena").rstrip(": ")), 1):
        linea = linea.strip()
        if not linea or linea.startswith("#"):
            continue
        campos = [c.strip() for c in linea.split(",")]
        if len(campos) != 4 or not all(campos):
            errs.append(f"{etiqueta}linea {num}: se esperan 4 campos (test, dueño, fecha, issue)")
            continue
        test, _dueno, fecha, _issue = campos
        try:
            test = normalizar_nombre(test)
        except ValueError as e:
            errs.append(f"{etiqueta}linea {num}: nombre de test invalido: {e}")
            continue
        if POLITICA_OS and re.search(r"[*?\s]", test):
            errs.append(f"{etiqueta}linea {num}: el nombre '{test}' no admite comodines (* ?) ni espacios: un test por linea")
            continue
        try:
            d = parsear_fecha(fecha)
        except ValueError:
            errs.append(f"{etiqueta}linea {num}: fecha no valida '{fecha}' (se exige AAAA-MM-DD)")
            continue
        lineas.append((num, test))
        if test not in tests or d < tests[test]:
            tests[test] = d
    return tests, lineas


def validar_cuarentena(path, critical_path, hoy, base_path=None):
    """Devuelve (ok, errores, vencidas). vencidas = tests cuya cuarentena caduco a fecha `hoy` (`AAAA-MM-DD`; invalida => ErrorDeUso).
    Reglas sobre el CONJUNTO (no sobre la primera linea de cada test): <= TOPE_CUARENTENA tests distintos, fecha mas antigua por test,
    ninguna fecha futura, ningun critico en ninguna linea. `base_path` (el mismo fichero en la rama base, p. ej. `git show origin/main:...`):
    un test que ya estaba en cuarentena conserva su fecha; reescribirla para renovar es un error (la prorroga es una decision, no una edicion).
    `base_path=None` = sin comprobacion de base; una base VACIA ("") es ErrorDeUso (no apaga la proteccion en silencio) y una inexistente tambien:
    si la base no tiene fichero, se pasa un fichero vacio. Limite inherente (NB-6): sin memoria entre PRs, borrar la linea en un PR y volver a
    añadirla en otro renueva la cuarentena; es decision humana en la revision."""
    try:
        hoy = parsear_fecha(hoy)
    except ValueError as e:
        raise ErrorDeUso(f"--hoy invalido: {e}")
    if base_path is not None and not base_path:
        raise ErrorDeUso("--base vacio: la proteccion de renovacion quedaria apagada; pasa la ruta del fichero de la base (o un fichero VACIO si no existe alli)")
    errs, vencidas = [], []
    criticos = _leer_criticos(critical_path, errs)
    tests, lineas = _leer_cuarentena(path, errs)
    base = _leer_cuarentena(base_path, errs, "base: ")[0] if base_path is not None else None
    for num, test in lineas:
        if _es_critico(test, criticos):
            errs.append(f"linea {num}: {test} es critico (🔒) y no puede entrar en cuarentena")
    if len(tests) > TOPE_CUARENTENA:
        errs.append(f"tope de {TOPE_CUARENTENA} tests en cuarentena superado ({len(tests)})")
    for test, fecha in tests.items():
        if fecha > hoy:
            errs.append(f"fecha futura para {test}: {fecha.isoformat()}")
    if base is not None:
        for test, fecha in tests.items():
            if test in base and fecha != base[test]:
                errs.append(f"fecha reescrita para {test}: base {base[test].isoformat()} -> {fecha.isoformat()} (no se renueva editando la fecha)")
    for test, fecha in tests.items():
        if hoy > parsear_fecha(sumar_dias_habiles(fecha.isoformat(), DIAS_CUARENTENA)):
            vencidas.append(test)
    if vencidas:
        errs.append("cuarentena vencida: " + ", ".join(vencidas))
    return (not errs, errs, vencidas)
# ==== FIN DEL BLOQUE CANONICO DE CUARENTENA ====


def _main(argv):
    if len(argv) >= 2 and argv[0] == "jobs":
        with open(argv[1]) as f:
            print(json.dumps(clasificar_jobs(json.load(f)), ensure_ascii=False, indent=1))
        return 0
    if len(argv) >= 2 and argv[0] == "tests":
        try:
            print(json.dumps(clasificar_tests(argv[1]), ensure_ascii=False, indent=1))
        except ValueError as e:
            print(f"ERROR: {e}", file=sys.stderr)
            return 1
        return 0
    if len(argv) >= 3 and argv[0] == "decide":
        jobs = []
        if len(argv) >= 4:
            with open(argv[3]) as f:
                jobs = json.load(f)
        print("run=" + ("true" if debe_clasificar(argv[1], argv[2], jobs) else "false"))
        return 0
    if len(argv) >= 4 and argv[0] == "cuarentena" and argv[2] == "--critical":
        hoy = dt.date.today().isoformat()
        base = None
        rest = argv[4:]
        while rest:
            if rest[0] == "--hoy" and len(rest) >= 2:
                hoy, rest = rest[1], rest[2:]
            elif rest[0] == "--base" and len(rest) >= 2:
                base, rest = rest[1], rest[2:]
            else:
                print(__doc__)
                return 2
        try:
            ok, errs, _ = validar_cuarentena(argv[1], argv[3], hoy, base)
        except ErrorDeUso as e:
            print(f"ERROR: {e}", file=sys.stderr)
            return 2
        for e in errs:
            print(e)
        print("CUARENTENA OK" if ok else "CUARENTENA ERROR")
        return 0 if ok else 1
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
