#!/usr/bin/env bash
# T-05: ¿lleva el PR la etiqueta `ci-full` AHORA? Lee el estado VIVO (gh api), no el payload del evento: `pull_request` de rspec.yml no incluye `labeled`
# y un re-run reutiliza el payload original, así que una etiqueta puesta después de abrir/empujar no estaría en github.event.pull_request.labels.
# Entradas: REPO (owner/repo), PR (número), GH_TOKEN. Salida (siempre rc 0): `full` (ci-full presente O no se pudo leer: fail closed, los specs corren) | `gated`.
# -i: igual que `contains()` de Actions (ignora mayúsculas); la etiqueta solo puede FORZAR que corran los specs.
# La etiqueta debe estar puesta ANTES de lanzar (o relanzar) el run: no reacciona sola a un `labeled` tardío.
set -uo pipefail
[ -n "${REPO:-}" ] && [ -n "${PR:-}" ] || { echo full; exit 0; }
labels=$(gh api "repos/$REPO/pulls/$PR" --jq '.labels[].name' 2>/dev/null) || { echo full; exit 0; }
if printf '%s\n' "$labels" | grep -Fixq 'ci-full'; then echo full; else echo gated; fi
