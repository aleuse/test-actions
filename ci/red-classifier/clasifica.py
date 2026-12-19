#!/usr/bin/env python3
"""Clasificador de rojos (T-08) y validador de cuarentena temporal.

Solo lectura: no escribe en el repo, no llama a la API de GitHub (los datos de jobs llegan en un fichero JSON).
Uso:
  clasifica.py jobs <fichero.json>                       -> JSON con el veredicto por job (intento 1 frente a rerun)
  clasifica.py decide <conclusion> <run_attempt> [<jobs-intento-1.json>]  -> `run=true|false` (¿clasificar este run? ver debe_clasificar)
  clasifica.py cuarentena <ci/quarantine.txt> --critical <ci/critical.txt> [--hoy AAAA-MM-DD]
                                                         -> exit 0 si todo vigente; 1 si hay error o entrada vencida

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
import sys

AGREGADORES = {"ci-summary", "ci-gate", "test / RSpec", "test / Reintento de shards", "Reintento de shards"}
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


def validar_cuarentena(path, critical_path, hoy):
    """Devuelve (ok, errores, vencidas). vencidas = tests cuya cuarentena caduco a fecha `hoy`."""
    errs, vencidas = [], []
    criticos = set()
    try:
        with open(critical_path) as f:
            for linea in f:
                linea = linea.strip()
                if linea and not linea.startswith("#"):
                    criticos.add(linea)
    except FileNotFoundError:
        errs.append(f"no existe la lista de criticos: {critical_path}")
    tests = {}
    with open(path) as f:
        for num, linea in enumerate(f, 1):
            linea = linea.strip()
            if not linea or linea.startswith("#"):
                continue
            campos = [c.strip() for c in linea.split(",")]
            if len(campos) != 4 or not all(campos):
                errs.append(f"linea {num}: se esperan 4 campos (test, dueño, fecha, issue)")
                continue
            test, _dueno, fecha, _issue = campos
            try:
                dt.date.fromisoformat(fecha)
            except ValueError:
                errs.append(f"linea {num}: fecha no valida '{fecha}'")
                continue
            if test in criticos:
                errs.append(f"linea {num}: {test} es critico (🔒) y no puede entrar en cuarentena")
            tests.setdefault(test, fecha)
    if len(tests) > TOPE_CUARENTENA:
        errs.append(f"tope de {TOPE_CUARENTENA} tests en cuarentena superado ({len(tests)})")
    for test, fecha in tests.items():
        if hoy > sumar_dias_habiles(fecha, DIAS_CUARENTENA):
            vencidas.append(test)
    if vencidas:
        errs.append("cuarentena vencida: " + ", ".join(vencidas))
    return (not errs, errs, vencidas)


def _main(argv):
    if len(argv) >= 2 and argv[0] == "jobs":
        with open(argv[1]) as f:
            print(json.dumps(clasificar_jobs(json.load(f)), ensure_ascii=False, indent=1))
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
        if len(argv) >= 6 and argv[4] == "--hoy":
            hoy = argv[5]
        ok, errs, _ = validar_cuarentena(argv[1], argv[3], hoy)
        for e in errs:
            print(e)
        print("CUARENTENA OK" if ok else "CUARENTENA ERROR")
        return 0 if ok else 1
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
