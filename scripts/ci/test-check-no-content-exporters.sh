#!/usr/bin/env bash
# Pruebas de scripts/ci/check-no-content-exporters.sh con Cargo.lock de fixture (rojo/verde). Sin red. EXIT 0 = todo verde.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
G=scripts/ci/check-no-content-exporters.sh
fail=0
ok() { echo "ok   - $1"; }
ko() { echo "FAIL - $1"; fail=1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/nocexp.XXXXXX"); trap 'rm -rf "$T"' EXIT

# (a) Cargo.lock real del repo: debe pasar.
bash "$G" Cargo.lock >"$T/a.out" 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "(a) Cargo.lock real del repo pasa (rc=0)" || { cat "$T/a.out"; ko "(a) Cargo.lock real debe pasar, rc=$rc"; }

# (b) fixture con un exportador de contenido (Langfuse + OTLP): debe fallar con rc!=0 y nombrar el crate.
cat >"$T/bad.lock" <<'L'
version = 4

[[package]]
name = "serde"
version = "1.0.200"

[[package]]
name = "langfuse"
version = "0.1.0"

[[package]]
name = "opentelemetry-otlp"
version = "0.27.0"
L
bash "$G" "$T/bad.lock" >"$T/b.out" 2>&1; rc=$?
if [ "$rc" -ne 0 ] && grep -q 'langfuse' "$T/b.out" && grep -q 'opentelemetry-otlp' "$T/b.out"; then
  ok "(b) fixture con exportadores falla (rc=$rc) y nombra los crates"
else
  cat "$T/b.out"; ko "(b) fixture con exportadores debe fallar nombrando los crates, rc=$rc"
fi

# (c) fixture sin crates prohibidos (incluye opentelemetry core, que no es exportador): debe pasar.
cat >"$T/good.lock" <<'L'
version = 4

[[package]]
name = "serde"
version = "1.0.200"

[[package]]
name = "opentelemetry"
version = "0.27.0"

[[package]]
name = "tokio"
version = "1.40.0"
L
bash "$G" "$T/good.lock" >"$T/c.out" 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "(c) fixture sin exportadores pasa (rc=0)" || { cat "$T/c.out"; ko "(c) fixture sin exportadores debe pasar, rc=$rc"; }

[ "$fail" -eq 0 ] && echo "TODO VERDE" || echo "HAY FALLOS"
exit "$fail"
