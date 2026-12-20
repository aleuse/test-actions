#!/usr/bin/env python3
"""Detector de claves duplicadas en un mismo mapeo YAML de workflows (stdlib, sin PyYAML).
GitHub rechaza (y actionlint avisa «key … is duplicated») claves repetidas en el mismo mapa; las claves
de `env`/`with` se comparan sin distinguir mayúsculas. Uso: ci-yaml-dupkeys.py <archivo.yml>...  rc 1 si hay duplicadas."""
import re, sys

KEY = re.compile(r'''^(?:"([^"]+)"|'([^']+)'|([^\s:#"'\[\]{}&*!|>%@`,-][^:#]*?|-[^\s:#][^:#]*?))\s*:(?:\s|$)''')

def flow_dups(val):
    """Claves repetidas en un mapa de flujo `{A: 1, A: 2}` (anidados incluidos; sin distinguir mayúsculas). Devuelve la lista de claves repetidas."""
    dups, stack, i, n = [], [], 0, len(val)
    # stack: [{"seen": set, "key": bool}] por cada `{`; `[` empuja None (las secuencias no tienen claves)
    tok, quote = "", None
    def flush(frame):
        k = tok.strip().strip("\"'").lower()
        if frame is not None and frame["key"] and k:
            (dups.append(k) if k in frame["seen"] else frame["seen"].add(k))
    while i < n:
        c = val[i]
        if quote:
            tok += c
            if c == quote:
                quote = None
        elif c in "\"'":
            quote = c; tok += c
        elif c == "{":
            stack.append({"seen": set(), "key": True}); tok = ""
        elif c == "[":
            stack.append(None); tok = ""
        elif c in "}]":
            if stack:
                stack.pop()
            tok = ""
        elif c == ":" and stack and stack[-1] is not None and stack[-1]["key"] and (i + 1 >= n or val[i + 1] in " ,}"):
            flush(stack[-1]); stack[-1]["key"] = False; tok = ""
        elif c == "," and stack:
            if stack[-1] is not None:
                stack[-1]["key"] = True
            tok = ""
        else:
            tok += c
        i += 1
    return dups


def depth(text):
    """Profundidad de `{`/`[` abiertos al final de `text` (ignora lo que va entre comillas)."""
    d, quote = 0, None
    for c in text:
        if quote:
            if c == quote:
                quote = None
        elif c in "\"'":
            quote = c
        elif c in "{[":
            d += 1
        elif c in "}]":
            d -= 1
    return d


def gather(lines, i, first):
    """Texto completo de un mapa/secuencia de flujo que empieza en `first` (línea i, 0-based) y puede seguir en varias líneas. Devuelve (texto, última_línea_consumida)."""
    text, j = first, i
    while depth(text) > 0 and j + 1 < len(lines):
        j += 1
        nxt = lines[j].strip()
        if "\"" not in nxt and "'" not in nxt:
            nxt = re.sub(r"\s#.*$", "", nxt)
        text += " " + nxt
    return text, j


def scan(path):
    out, stack, block = [], [], None   # stack: [(col, {clave_minuscula: línea})]
    with open(path, encoding="utf-8") as fh:
        lines = fh.read().splitlines()
    skip_to = 0
    for n, raw in enumerate(lines, 1):
        if n <= skip_to:
            continue
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        ind = len(raw) - len(raw.lstrip(" "))
        if block is not None:
            if ind > block:
                continue
            block = None
        text, col = raw.lstrip(" "), ind
        while text.startswith("- ") or text == "-":
            while stack and stack[-1][0] > col:
                stack.pop()
            if stack and stack[-1][0] == col:
                stack.pop()
            rest = text[1:]
            col += 1 + (len(rest) - len(rest.lstrip(" ")))
            text = rest.lstrip(" ")
            if not text:
                break
        if not text:
            continue
        if text.startswith("{") or text.startswith("["):   # mapa/secuencia de flujo como ítem de lista (puede ocupar varias líneas)
            full, last = gather(lines, n - 1, text)
            for d in flow_dups(full):
                out.append(f"{path}:{n}: clave «{d}» duplicada en un mapa de flujo `{{…}}`")
            skip_to = last + 1
            continue
        m = KEY.match(text)
        if not m:
            continue
        key = (m.group(1) or m.group(2) or m.group(3)).strip().lower()
        while stack and stack[-1][0] > col:
            stack.pop()
        if not stack or stack[-1][0] < col:
            stack.append((col, {}))
        seen = stack[-1][1]
        if key in seen:
            out.append(f"{path}:{n}: clave «{key}» duplicada (primera en la línea {seen[key]})")
        else:
            seen[key] = n
        val = text[m.end():].strip()
        if val.startswith("{") or val.startswith("["):
            val, last = gather(lines, n - 1, val)
            skip_to = last + 1
            for d in flow_dups(val):
                out.append(f"{path}:{n}: clave «{d}» duplicada en un mapa de flujo `{{…}}`")
        if re.match(r'^[|>][+-]?\d*\s*(#.*)?$', val):
            block = col
    return out

if __name__ == "__main__":
    bad = [m for p in sys.argv[1:] for m in scan(p)]
    print("\n".join(bad))
    sys.exit(1 if bad else 0)
