#!/usr/bin/env bash
# Diagnostico CI (solo pruebas sinteticas, no bloquea): importa los modulos de Dataproc con el MISMO interprete/venv y un entorno
# saneado, y imprime SOLO clases cerradas (ok|import_missing|permission_denied|native_library_missing|unknown) + codigo de salida y
# la version de Python; nunca el texto de la excepcion, rutas ni variables. Responde a «bind dataproc: Protocol» (propuesta de E).
set -uo pipefail
PY=${AIOS_TEST_DATAPROC_PYTHON:?}; SRC=${AIOS_TEST_DATAPROC_SRC:?}
for mod in aios_dataproc aios_dataproc.engine aios_dataproc.ingest aios_dataproc.protocol aios_readers duckdb pyarrow; do
  out=$(env -i PATH=/usr/bin:/bin PYTHONPATH="$SRC" PYTHONDONTWRITEBYTECODE=1 "$PY" -c "
import importlib,sys
try:
    importlib.import_module('$mod'); print('ok')
except ModuleNotFoundError: print('import_missing')
except PermissionError: print('permission_denied')
except ImportError as e: print('native_library_missing' if 'cannot open shared object' in str(e) or 'undefined symbol' in str(e) else 'import_missing')
except BaseException: print('unknown')
" 2>/dev/null); echo "dataproc-preflight module=$mod class=${out:-unknown}"
done
echo "dataproc-preflight python=$("$PY" -c 'import sys;print("%d.%d.%d"%sys.version_info[:3])' 2>/dev/null || echo unknown) uid=$(id -u) cgroup_v2=$([ -f /sys/fs/cgroup/cgroup.controllers ] && echo yes || echo no)"
