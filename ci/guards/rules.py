"""Guardas de standar-api (RSpec). Cada guarda mide ella misma su baseline (ver engine.py).

Definiciones del Plan de aceleración V3, T-12 (NV-G1): R1, R2, R4 y R6 son contadores; R3 (`:truncation`) y R5
(`before(:all)`) se REDEFINEN porque su versión amplia bloqueaba PR legítimos (FP 30 % en los últimos 40 PR, EXP-25):
  R3 solo cuenta `:truncation` declarado en un spec SIN motivo escrito al lado y fuera de un grupo con hilos.
  R5 solo cuenta `before(:all|:context)` cuyo cuerpo MUTA estado (filas, DDL, ENV, conexiones, hilos, caché).
Las exenciones se miran en el BLOQUE (grupo/ejemplo) de la línea, no en el archivo entero.

MODOS: único punto de configuración. "block" = rc 1 con ocurrencias nuevas; "warn" = solo aviso.
"""
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
try:
    import engine  # noqa: E402
except Exception as _e:  # noqa: BLE001  un motor roto es un problema de ENTORNO (rc 2), no un «ROJO» de las guardas
    sys.stderr.write("GUARDAS: ENTORNO: no pude cargar el motor (%s: %s)\n" % (type(_e).__name__, _e))
    sys.exit(2)

DEFAULT_REF = "origin/develop"
HASH = "#"
MODES = {"R1": "block", "R2": "block", "R3": "block", "R4": "block", "R5": "block", "R6": "block"}


def _is_spec(rel):
    return rel.startswith("spec/") and rel.endswith(".rb")


def _is_spec_file(rel):
    return _is_spec(rel) and rel.endswith("_spec.rb")


# ---------- utilidades comunes ----------

def _comment_text(line):
    stripped = line.lstrip()
    if stripped.startswith(HASH):
        return stripped
    code = engine.strip_trailing_comment(line, HASH)
    return line[len(code):] if len(code) < len(line) else ""


def _block_above(lines, i):
    parts = []
    j = i - 1
    while j >= 0 and engine.is_comment_line(lines[j], HASH):
        parts.append(lines[j].strip())
        j -= 1
    return " ".join(reversed(parts))


def _below_block(lines, i):
    parts = []
    j = i + 1
    while j < len(lines) and engine.is_comment_line(lines[j], HASH):
        parts.append(lines[j].strip())
        j += 1
    return " ".join(parts)


def _reasoned(lines, i, mlines):
    """Motivo escrito: comentario en la línea con >= 3 palabras distintas de >= 3 letras, o bloque contiguo
    encima/debajo con >= 5 (ver engine.reason_ok: ni `xx yy zz` ni `xxxxxxx` valen). El comentario de la línea se
    toma del enmascarado, no de un `#` ingenuo."""
    own = lines[i].lstrip() if engine.is_comment_line(lines[i], HASH) else engine.comment_tail(lines[i], mlines[i])
    return bool((own and engine.reason_ok(own, 3)) or engine.reason_ok(_block_above(lines, i), 5)
                or engine.reason_ok(_below_block(lines, i), 5))


def _group_span(lines, i, opener_on_line=False):
    """(inicio, fin) del bloque que rodea la línea i; con opener_on_line, el que abre la propia línea i."""
    if opener_on_line and engine.OPENER_DO.search(engine.strip_trailing_comment(lines[i], HASH)):
        return engine.block_span(lines, i)
    enc = engine.enclosing_lines(lines, i)
    return engine.block_span(lines, enc[0]) if enc else (0, len(lines) - 1)


R3_CONCURRENCY = re.compile(r"Thread\.(?:new|start)|Concurrent::|\bfork\b|concurren|Queue\.new|CountDownLatch|Barrier", re.I)


def _children_of(lines, g):
    """Líneas hijas directas (misma sangría que la primera no vacía) del bloque que abre la línea g (-1 = archivo)."""
    a, b = engine.block_span(lines, g) if g >= 0 else (-1, len(lines))
    child = None
    for k in range(a + 1, b):
        if lines[k].strip():
            child = engine.indent_of(lines[k])
            break
    if child is None:
        return []
    return [k for k in range(a + 1, b) if lines[k].strip() and engine.indent_of(lines[k]) == child]


def _concurrent_group(lines, mlines, i, opener_on_line=False):
    """Hilos/latches en el grupo de la línea, o en un helper `def` hijo directo de cualquier grupo que la contiene
    (los helpers de carrera se definen una vez arriba y los usan varios grupos)."""
    a, b = _group_span(lines, i, opener_on_line)
    if R3_CONCURRENCY.search("\n".join(mlines[a:b + 1])):
        return True
    groups = engine.enclosing_lines(lines, i) + ([i] if opener_on_line else [])
    for g in (groups or [-1]):
        for k in _children_of(lines, g):
            if re.match(r"\s*def\s", mlines[k]):
                ha, hb = engine.block_span(lines, k)
                if R3_CONCURRENCY.search("\n".join(mlines[ha:hb + 1])):
                    return True
    return False


# ---------- R1: sleep ----------
R1_RX = r"(?<![\w.:@$])(?:Kernel\.)?sleep(?:\s*\(\s*|\s+)[\w@.]"
R1_THREAD = re.compile(r"Thread\.(?:new|start)")
R1_MODIFIER = re.compile(r"\bsleep\b[^#\n]*\b(?:until|while)\b")
R1_LOOP_OPEN = re.compile(r"^\s*(?:until|while)\b|\bloop\s+do\b")
R1_DEADLINE = re.compile(r"deadline|Timeout|timeout|attempts|retries|max_tries|monotonic|clock_gettime|raise\b")


def r1(text, rel):
    """sleep real. No cuenta el que explica su razón, el modificador de sondeo (`sleep 0.1 until cond`), el de un
    bucle `until/while/loop` CON plazo (deadline/timeout/raise dentro del bucle) que lo contiene, ni el de un hilo."""
    lines = text.split("\n")
    mlines = engine.mask(text, "rb").split("\n")
    out = []
    for n in engine.line_hits(text, R1_RX, HASH):
        i = n - 1
        if _reasoned(lines, i, mlines) or R1_MODIFIER.search(mlines[i]):
            continue
        enc = engine.enclosing_lines(lines, i, 4)
        if R1_THREAD.search(mlines[i]) or any(R1_THREAD.search(mlines[j]) for j in enc):
            continue
        looped = False
        for j in enc:
            if R1_LOOP_OPEN.search(mlines[j]):
                a, b = engine.block_span(lines, j)
                if R1_DEADLINE.search("\n".join(mlines[a:b + 1])):
                    looped = True
                    break
        if not looped:
            out.append(n)
    return out


# ---------- R2: reloj de pared ----------
R2_RX = r"(?<![\w.])(?:Time\.now|Date\.today|DateTime\.now)\b"
R2_EPOCH = re.compile(r"Time\.now\.to_[if]\b")
R2_PINNED = re.compile(r"(?:Timecop\.(?:freeze|travel)|travel_to|freeze_time)\s*\(?\s*(?:Time\.now|Date\.today)(?![\w.]*\s*[-+])")
R2_CLAIM_SYM = re.compile(r"(?<![\w:])(?:iat|exp|nbf)\s*:(?!:)")
R2_CLAIM_STR = re.compile(r"[\"'](?:iat|exp|nbf)[\"']\s*=>")


def _claim_on_line(line, mline):
    """¿Hay una clave de claim JWT en el CÓDIGO de la línea? `exp:` se busca en la línea ya enmascarada (no en un comentario
    ni dentro de una cadena); `"exp" =>` en la cruda, pero solo si sus comillas son código (siguen en el enmascarado)."""
    if R2_CLAIM_SYM.search(mline):
        return True
    code = line[:len(mline.rstrip())]
    return any(mline[m.start()] in "\"'" for m in R2_CLAIM_STR.finditer(code))
R2_BARE = re.compile(r"(?<![\w.])(?:Time\.now(?!\.to_[if])|Date\.today|DateTime\.now)")


def r2(text, rel):
    """Time.now/Date.today sin congelar. No cuenta: congelar el reloj en ESE instante (`Timecop.freeze(Time.now)`,
    `travel_to(Time.now)`; con `+ 1.day` sí cuenta), ni `Time.now.to_i`/`.to_f` EN LA MISMA LÍNEA que una clave de
    claim JWT (`exp:`/`iat:`/`nbf:`, `"exp" =>`), ni `x = Time.now.to_i` cuyo único uso es una línea de claim: son segundos de época para un token, el verificador usa el mismo reloj y la ventana es de
    decenas de segundos. Un `Time.now.to_i` de duración o de otro uso sí cuenta."""
    lines = text.split("\n")
    mlines = engine.mask(text, "rb").split("\n")
    claim_lines = [i for i, l in enumerate(lines) if _claim_on_line(l, mlines[i])]
    out = []
    for n in engine.line_hits(text, R2_RX, HASH):
        i = n - 1
        m = mlines[i]
        if R2_PINNED.search(m):
            continue
        if R2_EPOCH.search(m) and not R2_BARE.search(m):
            if _claim_on_line(lines[i], m):
                continue
            pure = re.match(r"\s*(\w+)\s*=\s*Time\.now\.to_[if]\s*$", m)
            if pure:   # `x = Time.now.to_i` cuyo único uso es una línea de claim
                uses = [k for k, l in enumerate(mlines) if k != i and re.search(r"(?<![\w.:@])%s\b" % re.escape(pure.group(1)), l)]
                if uses and all(k in claim_lines for k in uses):
                    continue
        out.append(n)
    return out


# ---------- R4: opt-out transaccional ----------
R4_RX = r"use_transactional_(?:tests|fixtures)\s*=\s*false\b"


def r4(text, rel):
    """Opt-out transaccional. No cuenta con motivo escrito ni dentro de un grupo con hilos (necesitan filas confirmadas)."""
    lines = text.split("\n")
    mlines = engine.mask(text, "rb").split("\n")
    out = []
    for n in engine.line_hits(text, R4_RX, HASH):
        i = n - 1
        if _reasoned(lines, i, mlines) or _concurrent_group(lines, mlines, i):
            continue
        out.append(n)
    return out


# ---------- R3: :truncation sin motivo ----------
R3_DECL = re.compile(
    r"^\s*(?:(?:RSpec\.)?(?:describe|context|feature|scenario|it|specify|example|shared_examples\w*|shared_context)\b"
    r"|(?:before\b[^\n]*?)?DatabaseCleaner\b|:truncation\b|truncation:)")
R3_META = re.compile(r"(?::truncation\b|\btruncation:\s*true\b)")


def r3(text, rel):
    """`:truncation` declarado sin motivo escrito y fuera de un grupo con hilos/latches."""
    if "truncation" not in text:
        return []
    lines = text.split("\n")
    mlines = engine.mask(text, "rb").split("\n")
    out = []
    for i, m in enumerate(mlines):
        if not R3_META.search(m) or not R3_DECL.match(m):
            continue
        if engine.escaped(lines, i, HASH) or _reasoned(lines, i, mlines) or _concurrent_group(lines, mlines, i, True):
            continue
        out.append(i + 1)
    return out


# ---------- R5: before(:all) que muta estado ----------
R5_OPEN = re.compile(r"\bbefore\s*(?:\(\s*)?:(?:all|context)\b")
R5_MUTATES = re.compile(
    r"\b(?:create|create!|create_list|build_and_create|insert|insert_all|insert_all!|upsert_all|update|update!|update_all|update_columns|"
    r"destroy|destroy_all|delete_all|delete|execute|exec_query|save|save!|find_or_create_by|find_or_create_by!|first_or_create|"
    r"first_or_create!|establish_connection|load_seed)\b"
    r"|Thread\.new|AiosSpecRoles|Rails\.cache\.(?:write|delete|clear|increment)|\bENV\[[^\]]+\]\s*=(?![=~])|\bENV\.(?:store|update|merge!)(?!\w)"
    r"|File\.(?:write|delete|open)|FileUtils\.|\bALTER\b|\bCREATE\s+(?:ROLE|TABLE|EXTENSION)\b")


def r5(text, rel):
    if "before" not in text:
        return []
    lines = text.split("\n")
    mlines = engine.mask(text, "rb").split("\n")
    out = []
    for i, m in enumerate(mlines):
        mo = R5_OPEN.search(m)
        if not mo or engine.escaped(lines, i, HASH):
            continue
        rest = m[mo.end():]
        if engine.OPENER_DO.search(rest.rstrip()) or rest.rstrip().endswith("{"):
            a, b = engine.block_span(lines, i)
            body = "\n".join(mlines[i + 1:b])
        else:
            body = rest
        if R5_MUTATES.search(body):
            out.append(i + 1)
    return out


# ---------- R6: ENV asignado ----------
R6_ASSIGN = re.compile(r"ENV\[[^\]]+\]\s*(?:\|\|)?=(?![=~])\s*(.*)$")
R6_STORE = re.compile(r"\bENV\.(?:store|update|merge!)(?!\w)")
R6_RESTORE_RHS = re.compile(r"^(?:nil\b|(?:orig\w*|prev\w*|old\w*|saved\w*|was\w*|before\w*|backup\w*)\b)")
R6_RESTORE_EXPR = re.compile(r"ENV\.(?:delete|replace)\b|ENV\[[^\]]+\]\s*=\s*(?:nil|orig\w*|prev\w*|old\w*|saved\w*)")
R6_WRAPPER = re.compile(r"\bwith_env\s*[({]|ClimateControl\.modify|\btemp_env\b|\bstub_env\b")
R6_HOOK_CHILD = re.compile(r"^\s*(?:after|around)\b")
R6_ASSIGN_IDENT = re.compile(r"ENV\[[^\]]+\]\s*=\s*([A-Za-z_]\w*)\s*$")
R6_KEY = re.compile(r"ENV\[\s*[\"']([^\"']+)[\"']\s*\]")


def r6(text, rel):
    """ENV asignado (`ENV[k] =`, `ENV.store/update/merge!`). No cuenta la restauración (`= previous`, `= nil`, variable leída
    antes de ENV, cualquier nombre) ni una asignación acotada por: (a) `ensure` + restauración en cualquier bloque que la
    contiene (incluido el `def`), (b) restauración en línea recta DESPUÉS en el mismo bloque, (c) un hook `after`/`around`
    hijo directo de un grupo ancestro (o del archivo) que restaura, o que envuelve en `with_env`/`ClimateControl.modify`
    la MISMA clave. Límite: una restauración en un grupo hermano o en un helper no se ve (usa guard-ok).
    Coste: una pasada precalcula spans y lecturas de ENV; luego cada asignación mira solo sus ancestros."""
    if "ENV" not in text:
        return []
    lines = text.split("\n")
    mlines = engine.mask(text, "rb").split("\n")
    nl = len(lines)
    env_read_vars = set(re.findall(r"\b(\w+)\s*=\s*[^=\n][^\n]*\bENV\b", "\n".join(mlines)))
    span_cache = {}
    kids_cache = {}
    hook_cache = {}

    def span(j):
        if j not in span_cache:
            span_cache[j] = engine.block_span(lines, j) if j >= 0 else (-1, nl)
        return span_cache[j]

    def kids(g):
        if g not in kids_cache:
            a, b = span(g)
            child = None
            for k in range(a + 1, b):
                if lines[k].strip():
                    child = engine.indent_of(lines[k])
                    break
            kids_cache[g] = [] if child is None else [k for k in range(a + 1, b) if lines[k].strip() and engine.indent_of(lines[k]) == child]
        return kids_cache[g]

    def hook(k):
        if k not in hook_cache:
            a, b = span(k)
            seg = "\n".join(mlines[a:b + 1])
            hook_cache[k] = (bool(R6_RESTORE_EXPR.search(seg)), seg if R6_WRAPPER.search(seg) else None, "\n".join(lines[a:b + 1]))
        return hook_cache[k]

    def restored(i, key):
        enc = engine.enclosing_lines(lines, i)
        for j in enc:                                   # (a) cláusula `ensure` PROPIA de un bloque contenedor (def/begin/do…)
            a, b = span(j)
            ind = engine.indent_of(lines[j])
            for k in range(a + 1, b + 1):
                if engine.indent_of(lines[k]) == ind and re.match(r"\s*ensure\b", mlines[k]):
                    if R6_RESTORE_EXPR.search("\n".join(mlines[k:b + 1])):
                        return True
        a, b = span(enc[0]) if enc else (-1, nl)        # (b) restauración en línea recta después, en el mismo bloque
        for k in range(i + 1, min(b + 1, nl)):
            if R6_RESTORE_EXPR.search(mlines[k]):
                return True
            mm = R6_ASSIGN_IDENT.search(mlines[k])
            if mm and mm.group(1) in env_read_vars:
                return True
            ea = re.search(r"\b(\w+)\.each(?:_pair)?\b", mlines[k])
            if ea and ea.group(1) in env_read_vars and "ENV[" in mlines[k]:   # previous.each { |k, v| ENV[k] = v }
                return True
        for g in enc + [-1]:                            # (c) hooks hijos directos de los grupos ancestros y del archivo
            for k in kids(g):
                if R6_HOOK_CHILD.match(mlines[k]):
                    has_restore, wrapper_seg, orig = hook(k)
                    if has_restore or (wrapper_seg is not None and (key is None or key in orig)):
                        return True
        return False

    out = []
    for i, m in enumerate(mlines):
        hit = False
        am = R6_ASSIGN.search(m)
        if am:
            mm = R6_ASSIGN.search(engine.strip_trailing_comment(lines[i], HASH))
            rhs = (mm.group(1) if mm else am.group(1)).strip()
            ident = re.match(r"^([A-Za-z_]\w*)\s*$", rhs)
            if R6_RESTORE_RHS.match(rhs) or (ident and ident.group(1) in env_read_vars):
                continue
            hit = True
        elif R6_STORE.search(m):
            hit = True
        if not hit or engine.escaped(lines, i, HASH):
            continue
        if re.search(r"\bENV\.delete\b", m):    # `value.nil? ? ENV.delete(key) : ENV[key] = value`: idioma de restauración
            continue
        ea = re.search(r"\b(\w+)\.each(?:_pair)?\b", m) or next((re.search(r"\b(\w+)\.each(?:_pair)?\b", mlines[j]) for j in engine.enclosing_lines(lines, i, 2) if re.search(r"\.each", mlines[j])), None)
        if ea and ea.group(1) in env_read_vars:   # `previous.each { |k, v| ENV[k] = v }` con `previous` leído de ENV
            continue
        km = R6_KEY.search(lines[i])
        if restored(i, km.group(1) if km else None):
            continue
        out.append(i + 1)
    return out


GUARDS = [
    engine.Guard("R1", "A", "sleep real en specs: congela el reloj o espera una condición observable",
                 _is_spec, r1, MODES["R1"]),
    engine.Guard("R2", "A", "Time.now/Date.today en specs sin congelar: usa travel_to/Time.current",
                 _is_spec, r2, MODES["R2"]),
    engine.Guard("R3", "B", ":truncation sin motivo escrito al lado (hilos/conexiones propias): añade un comentario con la razón",
                 _is_spec_file, r3, MODES["R3"]),
    engine.Guard("R4", "B", "use_transactional_tests = false: el estado queda fuera del rollback",
                 _is_spec_file, r4, MODES["R4"]),
    engine.Guard("R5", "B", "before(:all)/(:context) que muta estado (filas, DDL, ENV, conexiones, hilos, caché): fuga entre ejemplos",
                 _is_spec, r5, MODES["R5"]),
    engine.Guard("R6", "C", "ENV[...]= / ENV.store/update sin restauración acotada: usa un helper with_env o ensure/after",
                 _is_spec, r6, MODES["R6"]),
]

if __name__ == "__main__":
    sys.exit(engine.main(sys.argv[1:], GUARDS, DEFAULT_REF))
# comentario
