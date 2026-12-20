#!/usr/bin/env python3
"""Evaluador mínimo de expresiones de GitHub Actions (para pruebas locales de `if:`): ==, !=, &&, ||, !, paréntesis, cadenas, booleanos,
null, contains(), startsWith() y contextos por ruta con puntos (`vars.X`, `github.event.pull_request.labels.*.name`). Comparación de cadenas SIN distinguir mayúsculas
(como GitHub) y sin recortar. Una ruta ausente vale '' (como GitHub). Uso como módulo: ev(expr, ctx) con ctx = dict anidado."""
import re, sys

TOK = re.compile(r"\s*(==|!=|&&|\|\||!|\(|\)|,|'(?:[^']|'')*'|[A-Za-z_][\w.*-]*|\d+)")

def tokenize(s):
    s = s.strip(); out, i = [], 0
    while i < len(s):
        m = TOK.match(s, i)
        if not m: raise ValueError(f"expresión no soportada cerca de: {s[i:i+30]!r}")
        out.append(m.group(1)); i = m.end()
        while i < len(s) and s[i].isspace(): i += 1
    return out

def lookup(path, ctx):
    cur = [ctx]
    for part in path.split("."):
        nxt = []
        for c in cur:
            if part == "*":
                nxt.extend(c if isinstance(c, list) else [])
            elif isinstance(c, dict) and part in c: nxt.append(c[part])
            elif isinstance(c, list): nxt.extend(x[part] for x in c if isinstance(x, dict) and part in x)
        cur = nxt
    if "*" in path.split("."): return cur
    return cur[0] if cur else ""

def ci(v): return v.lower() if isinstance(v, str) else v

def ev(expr, ctx):
    t = tokenize(expr.strip().removeprefix("${{").removesuffix("}}")); pos = [0]
    def peek(): return t[pos[0]] if pos[0] < len(t) else None
    def eat(x=None):
        v = peek()
        if x is not None and v != x: raise ValueError(f"se esperaba {x!r} y hay {v!r}")
        pos[0] += 1; return v
    def truthy(v): return bool(v) and v != "0"
    def p_or():
        v = p_and()
        while peek() == "||":
            eat(); r = p_and(); v = v if truthy(v) else r
        return v
    def p_and():
        v = p_eq()
        while peek() == "&&":
            eat(); r = p_eq(); v = r if truthy(v) else v
        return v
    def p_eq():
        v = p_un()
        while peek() in ("==", "!="):
            op = eat(); r = p_un(); eq = ci(v) == ci(r)
            v = eq if op == "==" else not eq
        return v
    def p_un():
        if peek() == "!": eat(); return not truthy(p_un())
        return p_atom()
    def p_atom():
        x = eat()
        if x == "(":
            v = p_or(); eat(")"); return v
        if x.startswith("'"): return x[1:-1].replace("''", "'")
        if x == "true": return True
        if x == "false": return False
        if x == "null": return ""
        if x.isdigit(): return x
        if peek() == "(":   # función
            eat("("); args = []
            if peek() != ")":
                args.append(p_or())
                while peek() == ",": eat(); args.append(p_or())
            eat(")")
            f = x.lower()
            if f == "contains":
                a, b = args
                return any(ci(e) == ci(b) for e in a) if isinstance(a, list) else str(ci(b)) in str(ci(a))
            if f in ("always",): return True
            if f in ("cancelled", "failure", "success"): return f == "success"
            if f == "startswith": return str(ci(args[0])).startswith(str(ci(args[1])))
            raise ValueError(f"función no soportada: {x}")
        return lookup(x, ctx)
    v = p_or()
    if pos[0] != len(t): raise ValueError("sobran tokens")
    return v

if __name__ == "__main__":
    print(ev(sys.argv[1], {}))
