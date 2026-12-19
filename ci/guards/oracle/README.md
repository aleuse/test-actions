# Oráculo del enmascarado (herramienta MANUAL)

`engine.mask` es un tokenizador mínimo; este directorio lo contrasta con un analizador REAL para que su lógica no regrese a
ocultar código con clave de regla (el incidente de la ronda 2: un regex con backtick enmascaraba 40 líneas reales).

- Oráculo: `Ripper.lex` (el lexer de Ruby) con `oracle_ripper.ruby`; requiere `ruby`.
- `python3 -I ci/guards/oracle/compare.py [--repo .]` recorre todo el repo y cuenta: **líneas OCULTAS CON CLAVE** (código real con
  `sleep`/`Time.now`/`waitForTimeout`/`vi.*`… que el enmascarado esconde: debe dar **0**, sale con rc 1 si no), código enmascarado
  (informativo) y texto que queda visible (falso positivo asumido, informativo).
- `ci/guards/test_oracle.py` hace el mismo contraste sobre los FIXTURES (no sobre el repo) dentro de `unittest`; se omite si
  falta la herramienta (p. ej. el runner de CI sin `node_modules`). No corre en el gate ni en el workflow como paso aparte.
- Úsalo cada vez que toques `engine.py` (`_mask_js`/`_mask_rb`): corre `compare.py` y los tests, y pega el resultado en el informe.
