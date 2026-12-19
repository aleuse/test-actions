#!/usr/bin/env python3
"""T-12: motor de guardas con ratchet por archivo (solo stdlib, Python >= 3.9).

Idéntico en standar-api y standar-insurance-app; las reglas viven en rules.py.

Una guarda mide ella misma su baseline: cuenta ocurrencias en la BASE (merge-base de la rama con
la rama de integración) y en tu árbol de trabajo, archivo por archivo. Falla (rc 1) solo si algún
archivo AÑADE ocurrencias de una guarda; lo que ya existía no rompe, y lo que baja se acepta.
No hay archivo de baseline que mantener ni que se pueda desfasar.

  python3 -I ci/guards/engine.py check   [--base REF] [--repo DIR]   # el ratchet (gate local y CI)
  python3 -I ci/guards/engine.py measure [--repo DIR] [--json]       # conteo actual por guarda
  python3 -I ci/guards/engine.py list                                # guardas y su definición

Escape deliberado: un comentario `guard-ok: <motivo>` en la misma línea o en la anterior (con el comentario
propio del lenguaje) deja pasar ESA ocurrencia y queda en el diff. El motivo debe ser real: >= 3 palabras
distintas de >= 3 letras (sin contar `guard`/`ok`, y sin «palabras» de una sola letra repetida como `xxx`).

Las reglas que se aplican son las de la BASE cuando existen allí (se extraen con `git show` a un directorio
temporal); si la rama las modifica se ejecutan también las suyas y falla cualquiera de las dos.

Códigos: 0 verde · 1 rojo (ocurrencias nuevas) · 2 entorno (base no resolvible, no es repo git).
"""
import functools
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ESCAPE_RE = re.compile(r"guard-ok:(.*)$")
WORD_RE = re.compile(r"[A-Za-z\u00C0-\u017F]{3,}")
_NOISE = ("guard", "ok")


def reason_ok(text, min_distinct):
    """True si `text` tiene >= min_distinct palabras distintas de >= 3 letras alfabéticas (sin `guard`/`ok` ni
    palabras de una sola letra repetida: `xxx`, `aaaa`). Es un proxy contra motivos vacíos, no un juicio de calidad."""
    seen = set()
    for w in WORD_RE.findall(text):
        lw = w.lower()
        if lw in _NOISE or len(set(lw)) == 1:
            continue
        seen.add(lw)
    return len(seen) >= min_distinct


class Guard(object):
    """id, descripción, alcance (rel->bool) y contador (text, rel)->[números de línea 1-based]."""

    def __init__(self, gid, cat, desc, scope, count, mode="block"):
        # mode: "block" (rc 1 si hay ocurrencias nuevas) | "warn" (solo imprime AVISO)
        self.id, self.cat, self.desc, self.scope, self.count, self.mode = gid, cat, desc, scope, count, mode


# ---------- utilidades de texto ----------

def strip_trailing_comment(line, marker):
    """Quita un comentario de línea final (marker '#' o '//') si el marcador no está dentro de comillas."""
    q = None
    i = 0
    n = len(line)
    while i < n:
        c = line[i]
        if q:
            if c == "\\":
                i += 2
                continue
            if c == q:
                q = None
        else:
            if c in "'\"`":
                q = c
            elif line.startswith(marker, i):
                if marker == "#" and i + 1 < n and line[i + 1] == "{":
                    i += 1
                    continue
                return line[:i]
        i += 1
    return line


def is_comment_line(line, marker):
    return line.lstrip().startswith(marker)


def _escape_in(line, marker):
    i = line.find(marker)
    while i >= 0:
        m = ESCAPE_RE.search(line[i:])
        if m and reason_ok(m.group(1), 3):
            return True
        i = line.find(marker, i + 1)
    return False


def escaped(lines, idx, marker):
    """True si la línea idx (0-based) lleva `guard-ok: <motivo real>` en ella o en la anterior (comentario)."""
    if _escape_in(lines[idx], marker):
        return True
    return idx > 0 and is_comment_line(lines[idx - 1], marker) and _escape_in(lines[idx - 1], marker)


def lang_of(marker):
    return "rb" if marker == "#" else "js"


_LINE_CAP = 20000          # una línea más larga no se tokeniza (enmascaramiento mínimo: se deja tal cual) y se avisa
_FILE_CAP = 3000000        # idem para un archivo entero
MASK_NOTES = []            # avisos del enmascarado (líneas/archivos no tokenizados); los imprime `check`


def _find_close(s, start, q, stop=None):
    """Índice de la comilla de cierre `q` antes de `stop` (por defecto, fin de s), con escapes; -1 si no hay."""
    i = start
    n = len(s) if stop is None else stop
    while i < n:
        c = s[i]
        if c == "\\":
            i += 2
            continue
        if c == q:
            return i
        i += 1
    return -1


_JS_REGEX_KW = re.compile(r"(?:^|[^\w$.])(?:return|typeof|case|in|of|void|delete|throw|yield|await|else|do)$")
_RB_REGEX_KW = re.compile(r"(?:^|[^\w.])(?:if|unless|when|and|or|not|return|then|puts|split|match|match\?|scan|gsub|sub|grep|while|until)$")
_PAIRS = {"(": ")", "[": "]", "{": "}", "<": ">"}


def _regex_end(s, i, stop=None):
    """Fin (índice del `/` de cierre) de un literal regex que empieza en s[i] == '/' antes de `stop`; -1 si no cierra."""
    j = i + 1
    n = len(s) if stop is None else stop
    in_class = False
    while j < n:
        c = s[j]
        if c == "\\":
            j += 2
            continue
        if in_class:
            if c == "]":
                in_class = False
        elif c == "[":
            in_class = True
        elif c == "/":
            return j
        j += 1
    return -1


def _regex_allowed(before, prev_sig, kw_re, chars):
    """¿Un `/` aquí abre un literal regex (y no una división)? `before` es una VENTANA corta de código previo (no el prefijo
    entero: el coste debe ser lineal en la longitud de la línea)."""
    if prev_sig == "":
        return True
    if prev_sig in chars:
        return True
    return bool(kw_re.search(before.rstrip()))


def _prev_window(res, i, width=14, limit=4000):
    """(último carácter significativo antes de i, ventana de hasta `width` caracteres que termina en él) sobre el buffer
    ya enmascarado `res` (los comentarios ya son espacios). Retrocede como mucho `limit` espacios."""
    j = i - 1
    steps = 0
    while j >= 0 and res[j] in " \t\r\n" and steps < limit:
        j -= 1
        steps += 1
    if j < 0 or steps >= limit:
        return "", ""
    return res[j], "".join(res[max(0, j - width):j + 1])


_JS_TOKEN = re.compile(r"[/'\"`]")


def _scan_template(text, i, lim):
    """Plantilla JS que abre text[i] == '`': devuelve (índice del backtick de cierre, [(a, b) tramos LITERALES]) o None si no
    cierra dentro del límite. Las expresiones `${…}` (con llaves, cadenas y plantillas anidadas) NO forman parte de los
    tramos literales: su código queda visible. Si algo no cuadra devuelve None y la plantilla se deja sin enmascarar."""
    lits = []
    seg = i + 1
    j = i + 1
    while j < lim:
        c = text[j]
        if c == "\\":
            j += 2
            continue
        if c == "`":
            lits.append((seg, j))
            return j, lits
        if c == "$" and text.startswith("${", j):
            lits.append((seg, j))
            e = _scan_expr(text, j + 2, lim)
            if e < 0:
                return None
            j = e + 1
            seg = j
            continue
        j += 1
    return None


def _scan_expr(text, j, lim):
    """Índice de la `}` que cierra una expresión `${` (que empieza en j), o -1."""
    depth = 1
    while j < lim:
        c = text[j]
        if c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return j
        elif c in "'\"":
            eol = text.find("\n", j)
            k = _find_close(text, j + 1, c, lim if eol < 0 else min(eol, lim))
            if k >= 0:
                j = k
        elif c == "`":
            t = _scan_template(text, j, lim)
            if t is None:
                return -1
            j = t[0]
        elif c == "/" and text.startswith("//", j):
            eol = text.find("\n", j)
            j = lim if eol < 0 else eol
            continue
        elif c == "/" and text.startswith("/*", j):
            e = text.find("*/", j + 2)
            j = lim if e < 0 else e + 1
        j += 1
    return -1


def _mask_js(text):
    """Enmascarado conservador para TS/JS, en UNA pasada lineal sobre el texto: comentarios `//` y `/* */`, cadenas '…' y
    "…" que cierran en la MISMA línea, y plantillas `…` (multilínea o con `${}`): solo se blanquea su texto LITERAL, el
    código de las expresiones `${…}` y lo que sigue queda visible. Los regex literales (con comillas, backticks o `/*`)
    se reconocen y se SALTAN sin enmascarar. Lo dudoso (plantilla que no cierra en 20 000 caracteres, cadena sin cierre)
    se deja SIN enmascarar. Líneas > 20 000 caracteres o archivos > 3 MB no se tokenizan (se avisa)."""
    n = len(text)
    if n > _FILE_CAP:
        MASK_NOTES.append("archivo de %d caracteres sin enmascarar (> %d)" % (n, _FILE_CAP))
        return text
    res = list(text)
    line_end = -1
    skip_line = False
    i = 0

    def blank(a, b):
        for k in range(a, min(b, n)):
            if res[k] != "\n":
                res[k] = " "

    while True:
        m = _JS_TOKEN.search(text, i)
        if not m:
            break
        i = m.start()
        if i > line_end:
            ls = text.rfind("\n", 0, i) + 1
            le = text.find("\n", i)
            line_end = n if le < 0 else le
            skip_line = (line_end - ls) > _LINE_CAP
            if skip_line:
                MASK_NOTES.append("línea de %d caracteres sin tokenizar" % (line_end - ls))
        if skip_line:
            i = line_end + 1
            continue
        c = text[i]
        if c == "/":
            if text.startswith("//", i):
                blank(i, line_end)
                i = line_end
                continue
            if text.startswith("/*", i):
                e = text.find("*/", i + 2)
                e = n if e < 0 else e + 2
                blank(i, e)
                i = e
                continue
            prev, win = _prev_window(res, i)
            if _regex_allowed(win, prev, _JS_REGEX_KW, "(,=:[!&|?{};"):
                j = _regex_end(text, i, line_end)
                if j > 0:
                    i = j + 1
                    continue
            i += 1
            continue
        if c in "'\"":
            j = _find_close(text, i + 1, c, line_end)
            if j >= 0:
                blank(i + 1, j)
                i = j + 1
            else:
                i += 1
            continue
        t = _scan_template(text, i, min(n, i + 20000))
        if t is None:
            i += 1
            continue
        end, lits = t
        for a, b in lits:
            blank(a, b)
        i = end + 1
    return "".join(res)


_HEREDOC = re.compile(r"<<([~-]?)([\"']?)([A-Za-z_]\w*)\2")
_RB_SPECIAL = re.compile(r"[#'\"/%<]")


def _rb_interp_end(line, i):
    """line[i] == '{' de un `#{`: índice del `}` que lo cierra (profundidad simple); -1 si no cierra en la línea."""
    depth = 0
    j = i
    n = len(line)
    while j < n:
        if line[j] == "{":
            depth += 1
        elif line[j] == "}":
            depth -= 1
            if depth == 0:
                return j
        j += 1
    return -1


def _blank_keep_interp(seg):
    """`seg` en blanco, salvo el código de cada `#{…}` (cuerpos de heredoc interpolado, %Q, %W, %()). Una interpolación
    que no cierra en el tramo deja el resto SIN enmascarar (dudoso)."""
    out = [" "] * len(seg)
    i = 0
    while True:
        k = seg.find("#{", i)
        if k < 0:
            break
        e = _rb_interp_end(seg, k + 1)
        if e < 0:
            out[k:] = seg[k:]
            break
        out[k:e + 1] = "#{" + _mask_rb(seg[k + 2:e]) + "}"   # el código se conserva; las cadenas que contiene, enmascaradas
        i = e + 1
    return "".join(out)


def _rb_mask_string(line, i, q, res, interp):
    """Enmascara la cadena que abre line[i] (comilla q) si cierra en la misma línea, conservando `#{…}` en las
    interpoladas. Devuelve el índice siguiente al cierre, o -1 si no cierra (se deja sin enmascarar)."""
    n = len(line)
    j = i + 1
    keep = []
    while j < n:
        c = line[j]
        if c == "\\":
            j += 2
            continue
        if interp and c == "#" and line.startswith("#{", j):
            e = _rb_interp_end(line, j + 1)
            if e < 0:
                return -1
            keep.append((j, e + 1))
            j = e + 1
            continue
        if c == q:
            for k in range(i + 1, j):
                res[k] = " "
            for a, b in keep:           # se restaura el código de las interpolaciones (con sus propias cadenas enmascaradas)
                res[a:b] = "#{" + _mask_rb(line[a + 2:b - 1]) + "}"
            return j + 1
        j += 1
    return -1


def _mask_rb(text):
    """Enmascarado conservador para Ruby, por línea y en tiempo lineal: comentarios `#`, `=begin/=end`, cadenas '…' y "…"
    (conserva `#{}`) que cierran en la misma línea, literales %w/%i/%q/%s en una línea (%Q/%W/%I/%x/%() conservan `#{}`) y
    cuerpos de heredoc (`<<~X`, `<<-X`, `<<X`; los no crudos conservan `#{}`). Los regex literales se saltan sin
    enmascarar. Cadenas multilínea y lo dudoso quedan SIN enmascarar. Líneas > 20 000 caracteres no se tokenizan."""
    if len(text) > _FILE_CAP:
        MASK_NOTES.append("archivo de %d caracteres sin enmascarar (> %d)" % (len(text), _FILE_CAP))
        return text
    out = []
    heredoc = None      # (terminador, indentable, crudo) del heredoc cuyo cuerpo se está leyendo
    pending = []        # heredocs abiertos en la línea actual, a leer desde la siguiente
    in_begin = False
    for line in text.split("\n"):
        if heredoc:
            term, indentable, raw = heredoc
            if (line.strip() if indentable else line) == term:
                heredoc = None
                out.append(line)
            else:
                out.append(" " * len(line) if raw else _blank_keep_interp(line))
            if heredoc is None and pending:
                heredoc = pending.pop(0)
            continue
        if in_begin:
            if line.startswith("=end"):
                in_begin = False
            out.append(" " * len(line))
            continue
        if line.startswith("=begin"):
            in_begin = True
            out.append(" " * len(line))
            continue
        if len(line) > _LINE_CAP:
            MASK_NOTES.append("línea de %d caracteres sin tokenizar" % len(line))
            out.append(line)
            continue
        if not _RB_SPECIAL.search(line):
            out.append(line)
            continue
        res = list(line)
        n = len(line)
        i = 0
        while i < n:
            mt = _RB_SPECIAL.search(line, i)
            if not mt:
                break
            i = mt.start()
            c = line[i]
            prev, before = _prev_window(res, i)
            if c == "#":
                for k in range(i, n):
                    res[k] = " "
                break
            if c in "'\"":
                j = _rb_mask_string(line, i, c, res, c == '"')
                i = j if j > 0 else i + 1
                continue
            if c == "/":
                if _regex_allowed(before, prev, _RB_REGEX_KW, "(,=~!&|?{;:["):
                    j = _regex_end(line, i)
                    if j > 0:
                        i = j + 1
                        continue
                i += 1
                continue
            if c == "%" and i + 1 < n:
                nx = line[i + 1]
                d = None
                letter = ""
                start = i + 2
                if nx in "wWiIqQsxr" and i + 2 < n and line[i + 2] in "[({<|!/^":
                    d = line[i + 2]
                    letter = nx
                    start = i + 3
                elif nx in "[({<|!" and _regex_allowed(before, prev, _RB_REGEX_KW, "(,=~!&|?{;:["):
                    d = nx
                if d is not None:
                    close = _PAIRS.get(d, d)
                    j, depth = start, 1
                    while j < n:
                        if line[j] == "\\":
                            j += 2
                            continue
                        if close != d and line[j] == d:
                            depth += 1
                        elif line[j] == close:
                            depth -= 1
                            if depth == 0:
                                break
                        j += 1
                    if j < n:
                        if nx != "r":
                            seg = line[start:j]
                            res[start:j] = list(" " * len(seg)) if letter in ("w", "i", "q", "s") else list(_blank_keep_interp(seg))
                        i = j + 1
                        continue
                i += 1
                continue
            if c == "<" and line.startswith("<<", i):
                hm = _HEREDOC.match(line, i)
                if hm and (hm.group(1) or (hm.group(3).isupper() and (prev in "=(,[{|&:" or prev == ""))):
                    pending.append((hm.group(3), bool(hm.group(1)), hm.group(2) == "'"))
                    i = hm.end()
                    continue
            i += 1
        out.append("".join(res))
        if pending and heredoc is None:
            heredoc = pending.pop(0)
    return "\n".join(out)


@functools.lru_cache(maxsize=4)
def _mask_cached(text, lang):
    return _mask_rb(text) if lang == "rb" else _mask_js(text)


def mask(text, lang):
    """Devuelve `text` con comentarios y CONTENIDO de cadenas sustituidos por espacios (misma longitud y mismos saltos
    de línea: posiciones y números de línea no cambian). Ver _mask_js/_mask_rb: es un tokenizador MÍNIMO y conservador
    (por línea); lo que no reconoce con certeza se deja sin enmascarar. Resultado en caché (varias guardas piden el mismo)."""
    return _mask_cached(text, lang)


def comment_tail(line, mline):
    """Comentario final de la línea según el ENMASCARADO (no según un `#`/`//` ingenuo: un regex literal puede llevarlos).
    El enmascarado deja las comillas de las cadenas, así que lo que queda en blanco al final solo puede ser un comentario."""
    m = mline.rstrip()
    return line[len(m):] if len(m) < len(line.rstrip()) else ""


def line_hits(text, regex, marker):
    """Líneas de código que casan regex (comentarios y contenido de cadenas ignorados), salvo las con `guard-ok`."""
    rx = re.compile(regex)
    masked = mask(text, lang_of(marker))
    if not rx.search(masked):      # prefiltro: sin coincidencia en el texto entero no hay coincidencia por línea
        return []
    lines = text.split("\n")
    mlines = masked.split("\n")
    out = []
    for i, line in enumerate(mlines):
        if rx.search(line) and not escaped(lines, i, marker):
            out.append(i + 1)
    return out


OPENER_DO = re.compile(r"\bdo\b(\s*\|[^|]*\|)?\s*$")


def indent_of(line):
    return len(line) - len(line.lstrip())


def enclosing_lines(lines, i, max_levels=12):
    """Índices (0-based) de las líneas que abren los bloques que contienen la línea i, de dentro afuera
    (por indentación: una línea con menos sangría que la actual y no vacía)."""
    out = []
    cur = indent_of(lines[i]) if lines[i].strip() else 10 ** 6
    for j in range(i - 1, -1, -1):
        l = lines[j]
        if not l.strip():
            continue
        if indent_of(l) < cur:
            out.append(j)
            cur = indent_of(l)
            if len(out) >= max_levels or cur == 0:
                break
    return out


CONTINUATION = re.compile(r"^\s*(?:ensure|rescue|else|elsif|when)\b")


def block_span(lines, j):
    """(inicio, fin) 0-based inclusivo del bloque que abre la línea j, por indentación; Ruby termina en `end`,
    JS/TS en la primera línea posterior con igual o menor sangría (la de cierre `})`)."""
    ind = indent_of(lines[j])
    for k in range(j + 1, len(lines)):
        l = lines[k]
        if not l.strip():
            continue
        if indent_of(l) <= ind and not (indent_of(l) == ind and CONTINUATION.match(l)):
            return (j, k)
    return (j, len(lines) - 1)


def block_end(lines, start, open_re):
    """Índice (0-based, inclusive) donde acaba el bloque Ruby `do ... end` que empieza en `start`."""
    indent = len(lines[start]) - len(lines[start].lstrip())
    for j in range(start + 1, len(lines)):
        l = lines[j]
        if l.strip() and (len(l) - len(l.lstrip())) <= indent and re.match(r"\s*end\b", l):
            return j
    return len(lines) - 1


def balanced_span(text, open_idx):
    """Dado el índice de '(' devuelve el índice del ')' que lo cierra (ignora cadenas); -1 si no cierra."""
    depth = 0
    q = None
    i = open_idx
    n = len(text)
    while i < n:
        c = text[i]
        if q:
            if c == "\\":
                i += 2
                continue
            if c == q:
                q = None
        else:
            if c in "'\"`":
                q = c
            elif c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    return i
        i += 1
    return -1


# ---------- git ----------

def git(repo, *args, **kw):
    p = subprocess.run(["git", "-C", repo] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if p.returncode != 0 and not kw.get("ok_fail"):
        raise RuntimeError("git %s: %s" % (" ".join(args), p.stderr.decode("utf-8", "replace").strip()))
    return p.stdout.decode("utf-8", "replace"), p.returncode


def refresh_base(repo, ref, err=sys.stderr):
    """`git fetch origin <rama>` de SOLO la rama de la base (timeout 30 s, sin prompts) para no comparar contra un
    origin/<rama> obsoleto (daría falsos rojos con lo que develop ya trae). Si falla, sigue con la ref local y avisa."""
    m = re.match(r"^origin/(.+)$", ref or "")
    if not m or os.environ.get("GUARDS_NO_FETCH") == "1":
        return
    if m.group(1).startswith("-"):
        raise RuntimeError("nombre de rama base no válido (empieza por '-'): %r" % ref)
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0")
    try:
        p = subprocess.run(["git", "-C", repo, "fetch", "--quiet", "origin", "--", m.group(1)], stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=30, env=env)
        if p.returncode != 0:
            err.write("AVISO guardas: no pude actualizar %s (git fetch rc=%d); sigo con la ref local, que puede estar obsoleta.\n" % (ref, p.returncode))
    except (subprocess.TimeoutExpired, OSError):
        err.write("AVISO guardas: git fetch de %s agotó 30 s; sigo con la ref local, que puede estar obsoleta.\n" % ref)


def resolve_base(repo, base_arg, default_ref):
    """merge-base de HEAD con la rama de integración (o con --base / GUARDS_BASE)."""
    ref = base_arg or os.environ.get("GUARDS_BASE") or default_ref
    if ref.startswith("-"):
        raise RuntimeError("base no válida (empieza por '-'): %r" % ref)
    refresh_base(repo, ref)
    out, rc = git(repo, "merge-base", ref, "HEAD", ok_fail=True)
    if rc != 0 or not out.strip():
        raise RuntimeError("no resuelvo la base '%s' (¿falta `git fetch`?)" % ref)
    return out.strip()


def read_worktree(repo, rel):
    try:
        with open(os.path.join(repo, rel), encoding="utf-8", errors="replace") as f:
            return f.read()
    except (OSError, IOError):
        return None


def read_base(repo, base, rel):
    out, rc = git(repo, "show", "%s:%s" % (base, rel), ok_fail=True)
    return out if rc == 0 else None


def changed_files(repo, base, head=None):
    """[(ruta_base|None, ruta_actual)] de lo que difiere de la base: commits + sin commit + sin seguimiento
    (con head: solo base..head, sin árbol de trabajo; lo usa la medición de falsos positivos)."""
    pairs = {}
    out, _ = git(repo, "diff", "--no-ext-diff", "-M30%", "--name-status", "-z", base, *([head] if head else []))
    toks = out.split("\0")
    i = 0
    while i < len(toks) and toks[i]:
        st = toks[i]
        if st.startswith("R") or st.startswith("C"):
            old, new = toks[i + 1], toks[i + 2]
            pairs[new] = old if st.startswith("R") else None
            i += 3
        else:
            path = toks[i + 1]
            if st.startswith("D"):
                pass
            elif st.startswith("A"):
                pairs[path] = None
            else:
                pairs[path] = path
            i += 2
    if not head:
        out, _ = git(repo, "ls-files", "--others", "--exclude-standard", "-z")
        for p in out.split("\0"):
            if p:
                pairs[p] = None
    return sorted(pairs.items())


# ---------- ratchet ----------

def check(repo, guards, default_ref, base_arg=None, out=sys.stdout, head=None):
    del MASK_NOTES[:]
    _mask_cached.cache_clear()
    base = resolve_base(repo, base_arg, default_ref) if not head else (base_arg or resolve_base(repo, None, default_ref))
    blocking = []
    warnings = []
    for new, old in changed_files(repo, base, head):
        applicable = [g for g in guards if g.scope(new)]
        if not applicable:
            continue
        cur_text = read_base(repo, head, new) if head else read_worktree(repo, new)
        if cur_text is None:
            continue
        old_text = read_base(repo, base, old) if old else None
        for g in applicable:
            now = g.count(cur_text, new)
            before = g.count(old_text, old) if old_text is not None else []
            if len(now) > len(before):
                (warnings if g.mode == "warn" else blocking).append((g, new, len(before), now))
    for tag, items in (("AVISO GUARDA", warnings), ("GUARDA", blocking)):
        for g, rel, b, now in items:
            out.write("%s %s [%s] %s: %d → %d (+%d) en líneas %s\n    %s\n" % (
                tag, g.id, g.cat, rel, b, len(now), len(now) - b, ",".join(str(n) for n in now), g.desc))
    if MASK_NOTES:
        out.write("AVISO guardas: enmascarado mínimo en %d caso(s) (%s)%s\n" % (
            len(MASK_NOTES), MASK_NOTES[0], "" if len(MASK_NOTES) == 1 else " …"))
    if blocking:
        out.write("GUARDAS: ROJO (%d archivo/guarda con ocurrencias nuevas; base %s). Corrige, o declara la excepción "
                  "con `guard-ok: <motivo real>` en la línea.\n" % (len(blocking), base[:12]))
        return 1
    out.write("GUARDAS: OK (0 ocurrencias nuevas bloqueantes respecto a %s%s)\n" % (
        base[:12], "; %d aviso(s) en modo warn" % len(warnings) if warnings else ""))
    return 0


GUARDS_DIR = "ci/guards"


def _base_files(repo, base):
    out, rc = git(repo, "ls-tree", "--name-only", base, GUARDS_DIR + "/", ok_fail=True)
    return [p for p in out.splitlines() if p.endswith(".py") and "/test_" not in p and "/measure_" not in p] if rc == 0 else []


def check_with_base_rules(repo, guards, default_ref, base_arg, entry, out=sys.stdout):
    """Aplica las reglas de la BASE (si existen allí) y, si la rama las cambió, también las de la rama.
    Falla si cualquiera falla; rc 2 (entorno) manda sobre 0. Una rama que aflojara las guardas no se las salta."""
    base = resolve_base(repo, base_arg, default_ref)
    files = _base_files(repo, base)
    if not any(f.endswith("/rules.py") for f in files):
        return check(repo, guards, default_ref, base, out)  # la base aún no tiene guardas (T-12 sin integrar)
    tmp = tempfile.mkdtemp(prefix="guards-base-")
    try:
        for f in files:
            dest = os.path.join(tmp, f)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            text, _ = git(repo, "show", "%s:%s" % (base, f))
            with open(dest, "w", encoding="utf-8") as fh:
                fh.write(text)
        env = dict(os.environ, GUARDS_NO_FETCH="1")
        p = subprocess.run([sys.executable, "-I", os.path.join(tmp, entry), "check", "--repo", repo, "--base", base,
                            "--no-base-exec"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
        base_rc = p.returncode
        out.write("[reglas de la BASE %s]\n%s" % (base[:12], p.stdout.decode("utf-8", "replace")))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    d, _ = git(repo, "diff", "--no-ext-diff", "--name-only", base, "--", GUARDS_DIR)
    u, _ = git(repo, "ls-files", "--others", "--exclude-standard", "--", GUARDS_DIR)
    changed = [l for l in (d + u).splitlines() if l.endswith(".py") and "/test_" not in l and "/measure_" not in l]
    branch_rc = 0
    if changed:
        out.write("AVISO guardas: la rama MODIFICA las reglas (%s). Un PR que solo afloja reglas sin añadir ocurrencias "
                  "pasa en verde: revisa el diff de ci/guards/ (CODEOWNERS del dueño).\n" % ", ".join(sorted(set(changed))))
        out.write("[reglas de la RAMA: ci/guards modificado]\n")
        branch_rc = check(repo, guards, default_ref, base, out)
    rcs = (base_rc, branch_rc)
    return 1 if 1 in rcs else (2 if any(r not in (0, 1) for r in rcs) else 0)


def tracked_files(repo):
    out, _ = git(repo, "ls-files", "--cached", "--others", "--exclude-standard", "-z")
    return sorted(set(p for p in out.split("\0") if p))


def measure(repo, guards):
    totals = dict((g.id, 0) for g in guards)
    per_file = dict((g.id, {}) for g in guards)
    for rel in tracked_files(repo):
        app = [g for g in guards if g.scope(rel)]
        if not app:
            continue
        text = read_worktree(repo, rel)
        if text is None:
            continue
        for g in app:
            n = len(g.count(text, rel))
            if n:
                totals[g.id] += n
                per_file[g.id][rel] = n
    return totals, per_file


def main(argv, guards, default_ref, entry="ci/guards/rules.py"):
    import argparse
    ap = argparse.ArgumentParser(description="guardas con ratchet (T-12)")
    ap.add_argument("cmd", choices=["check", "measure", "list"])
    ap.add_argument("--base")
    ap.add_argument("--repo", default=".")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--no-base-exec", action="store_true", help="no re-ejecutar con las reglas de la base (uso interno)")
    ap.add_argument("--head", help="solo medición: compara base..HEAD_REF en vez del árbol de trabajo")
    a = ap.parse_args(argv)
    repo = os.path.abspath(a.repo)
    if a.cmd == "list":
        for g in guards:
            print("%-3s cat=%s %s" % (g.id, g.cat, g.desc))
        return 0
    try:
        if a.cmd == "check":
            if a.head or a.no_base_exec or os.environ.get("GUARDS_NO_BASE_EXEC") == "1":
                return check(repo, guards, default_ref, a.base, head=a.head)
            return check_with_base_rules(repo, guards, default_ref, a.base, entry)
        totals, per_file = measure(repo, guards)
    except RuntimeError as e:
        sys.stderr.write("GUARDAS: ENTORNO: %s\n" % e)
        return 2
    except Exception as e:  # noqa: BLE001  un error interno de las reglas es de ENTORNO (rc 2), no un «ROJO» que engañe
        import traceback
        traceback.print_exc()
        sys.stderr.write("GUARDAS: ENTORNO: error interno (%s: %s); no es un hallazgo de las guardas\n" % (type(e).__name__, e))
        return 2
    if a.json:
        print(json.dumps({"counts": totals, "files": dict((k, len(v)) for k, v in per_file.items())}, indent=2, sort_keys=True))
    else:
        for g in guards:
            print("%-3s cat=%s count=%5d archivos=%4d  %s" % (g.id, g.cat, totals[g.id], len(per_file[g.id]), g.desc))
    return 0
