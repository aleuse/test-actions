#!/usr/bin/env bash
# Oraculo local de CI: reproduce en este Mac (podman) los jobs `build-tests` + `test-integration` de .github/workflows/ci.yml
# SIN duplicar su logica: lee el workflow y ejecuta sus pasos `run:` tal cual (scripts/ci/ci-local-steps.py) con los mismos
# scripts (prepare-db.sh, pack-test-bins.sh, test-parallel.sh y sus flags, read-pins.sh, start-seaweedfs.sh), ci/pins.env,
# ci/integration-skip.txt, ci/runner-env-skip.txt y las mismas env vars del job. Solo se sustituyen los pasos `uses:`
# (checkout, cache, artefactos) y los servicios (Postgres del job = contenedor del mismo pod; SeaweedFS = `weed` de la imagen
# fijada por start-seaweedfs.sh, via un shim de `docker`). Docs: docs/ci.md, seccion "Oraculo local".
#
# Uso: scripts/ci/ci-local.sh [opciones]
#   --rev REV        commit a probar (por defecto HEAD de este repo; solo cuenta lo COMMITEADO, como el checkout de CI)
#   --shard N        solo ese shard (repetible); por defecto todos los de la matriz del workflow (6)
#   --only SUBCAD    solo las pruebas cuyo nombre contiene SUBCAD (se pasa a test-parallel.sh --only; combinar con --shard N)
#   -j N             shards a la vez (por defecto 2; el Mac tiene 8 CPU y la VM de podman 16 GiB)
#   --bins FILE      reutiliza un aios-test-bins.tar.zst ya construido (salta build-tests); se valida antes de usarlo
#   --bins-sha256 H  (con --bins o tras build-tests) exige que el archivo tenga ese sha256; si no, aborta
#   --out DIR        directorio de salida (por defecto $CI_LOCAL_HOME/out/<fecha>-<sha8>)
#   --job-build-only construye y empaqueta (build-tests) y sale
#   --rebuild-image  reconstruye la imagen del runner
#   --keep-pods      no borra los pods/contenedores al terminar (depuracion)
#   --clean          al terminar borra SOLO los volumenes propios (ci-local-target, ci-local-cargo) que no esten montados por
#                    ningun contenedor (`podman ps -a --filter volume=`); si alguno esta en uso, no lo toca y sale con rc 1
#   --cleanup        con CI_LOCAL_RUN_ID_OVERRIDE=<id>: borra los pods de ESA ejecucion (etiqueta ci-local.run-id), verifica que
#                    ya no quedan y sale 0; si podman falla al listar o borrar, sale != 0 sin anunciar nada borrado
# Funciones de borrado y verificacion del tar: scripts/ci/ci-local-lib.sh (probadas por scripts/ci/test-ci-local-lib.sh).
# Salida (DIR): summary.md, summary.tsv, failed-tests.txt, ratchet.txt, build/, shard-N/{job.log,temp/ci-logs/...}
# Variables: CI_LOCAL_HOME (~/standar/cache/ci-local), CI_LOCAL_GATEWAY_REPO / CI_LOCAL_AGENTS_REPO (repos fuente de los
# checkouts hermanos), CI_LOCAL_TARGET_VOLUME / CI_LOCAL_CARGO_VOLUME, CARGO_BUILD_JOBS (2).
# Todo recurso creado lleva ci-local.run-id y ci-local.owner; solo se borra por etiqueta. Nunca ejecuta `podman volume prune`, `system prune` ni `image prune`: solo borra recursos con nombre propio.
set -uo pipefail

SELF=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$SELF/../.." && pwd)
HOME_DIR=${CI_LOCAL_HOME:-$HOME/standar/cache/ci-local}
GATEWAY_REPO=${CI_LOCAL_GATEWAY_REPO:-$HOME/standar/repos/standar-ai-gateway}
AGENTS_REPO=${CI_LOCAL_AGENTS_REPO:-$HOME/standar/repos/standar-agents}
VOL_TARGET=${CI_LOCAL_TARGET_VOLUME:-ci-local-target}
VOL_CARGO=${CI_LOCAL_CARGO_VOLUME:-ci-local-cargo}
BUILD_JOBS=${CARGO_BUILD_JOBS:-2}
REV=HEAD SHARDS=() ONLY="" JOBS=2 BINS="" BINS_SHA="" OUT="" BUILD_ONLY=0 REBUILD=0 KEEP=0 CLEAN=0 CLEANUP=0

while [ $# -gt 0 ]; do
  case "$1" in
    --rev) REV=$2; shift 2 ;;
    --shard) SHARDS+=("$2"); shift 2 ;;
    --only) ONLY=$2; shift 2 ;;
    -j) JOBS=$2; shift 2 ;;
    --bins) BINS=$2; shift 2 ;;
    --bins-sha256) BINS_SHA=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --job-build-only) BUILD_ONLY=1; shift ;;
    --rebuild-image) REBUILD=1; shift ;;
    --keep-pods) KEEP=1; shift ;;
    --clean) CLEAN=1; shift ;;
    --cleanup) CLEANUP=1; shift ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "argumento desconocido: $1 (ver --help)" >&2; exit 2 ;;
  esac
done

say() { echo "[ci-local $(date +%H:%M:%S)] $*"; }
die() { echo "[ci-local] ERROR: $*" >&2; exit 1; }
command -v podman >/dev/null || die "falta podman"
command -v jq >/dev/null || die "falta jq"
# shellcheck source=ci-local-lib.sh
. "$SELF/ci-local-lib.sh"

# Identidad de ejecucion: todo lo que se crea lleva la etiqueta ci-local.run-id=<id> y solo se borra por ESA etiqueta
# (nunca por prefijo de nombre ni glob). El id es unico (fecha + pid + aleatorio).
RUN_ID=${CI_LOCAL_RUN_ID_OVERRIDE:-$(date +%s)$$$RANDOM}
OWNER_LABEL=ci-local.owner=ci-local.sh
if [ "$CLEANUP" = 1 ]; then
  [ -n "${CI_LOCAL_RUN_ID_OVERRIDE:-}" ] || { echo "--cleanup exige CI_LOCAL_RUN_ID_OVERRIDE=<run-id> (lista: podman pod ls --filter label=ci-local.run-id --format '{{.Name}} {{.Labels}}')" >&2; exit 2; }
  if ci_local_remove_run "$RUN_ID" "$OWNER_LABEL"; then say "pods de la ejecucion $RUN_ID borrados y verificados"; exit 0; fi
  say "ERROR: la limpieza de la ejecucion $RUN_ID NO se completo (ver arriba)"; exit 1
fi

SHA=$(git -C "$REPO" rev-parse --verify "$REV^{commit}") || die "rev invalida: $REV"
[ -z "$(git -C "$REPO" status --porcelain --untracked-files=no)" ] || say "AVISO: hay cambios sin commitear; el oraculo prueba el commit $SHA (como el checkout de CI), no el arbol de trabajo"
GITDIR=$(cd "$REPO" && cd "$(git rev-parse --git-common-dir)" && pwd)
[ -n "$OUT" ] || OUT=$HOME_DIR/out/$(date +%Y%m%d-%H%M%S)-${SHA:0:8}
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
START=$(date +%s)

# --- workflow y pines (la misma definicion que CI) --------------------------------------------------------------------------
git -C "$REPO" show "$SHA:.github/workflows/ci.yml" > "$OUT/ci.yml" || die "no hay .github/workflows/ci.yml en $SHA"
git -C "$REPO" show "$SHA:ci/pins.env" > "$OUT/pins.env" || die "no hay ci/pins.env en $SHA"
PINS=$(bash "$REPO/scripts/ci/read-pins.sh" "$OUT/pins.env") || die "pines invalidos"
GW_SHA=$(echo "$PINS" | sed -n 's/^gateway_sha=//p'); AG_SHA=$(echo "$PINS" | sed -n 's/^agents_sha=//p')
RUST_VERSION=$(sed -n 's/^  RUST_VERSION: "\([^"]*\)".*/\1/p' "$OUT/ci.yml" | head -1)
[ -n "$RUST_VERSION" ] || die "no encuentro RUST_VERSION en ci.yml"
need_commit() { git -C "$1" cat-file -e "$2^{commit}" 2>/dev/null || git -C "$1" fetch -q origin "$2" 2>/dev/null || die "el commit $2 no esta en $1 (git fetch)"; }
need_commit "$GATEWAY_REPO" "$GW_SHA"; need_commit "$AGENTS_REPO" "$AG_SHA"
say "rev=${SHA:0:12} gateway=${GW_SHA:0:12} agents=${AG_SHA:0:12} rust=$RUST_VERSION jobs=$JOBS salida=$OUT"

# --- imagen -----------------------------------------------------------------------------------------------------------------
SEAWEED_IMAGE=$(sed -n 's/^IMAGE=\${SEAWEED_IMAGE:-\(.*\)}$/\1/p' "$REPO/scripts/ci/start-seaweedfs.sh" | head -1)
case "${SEAWEED_IMAGE%%/*}" in *.*) ;; *) SEAWEED_IMAGE=docker.io/$SEAWEED_IMAGE ;; esac
HASH=$(cat "$SELF/ci-local/Containerfile" "$SELF/ci-local/docker-shim.sh" | shasum | cut -c1-8)
IMAGE=localhost/aios-ci-local-runner:$RUST_VERSION-$HASH
if [ "$REBUILD" = 1 ] || ! podman image exists "$IMAGE"; then
  say "construyendo la imagen $IMAGE (ubuntu-24.04, python3.12, rust $RUST_VERSION, weed de $SEAWEED_IMAGE)"
  podman build -q -t "$IMAGE" --build-arg "RUST_VERSION=$RUST_VERSION" --build-arg "SEAWEED_IMAGE=$SEAWEED_IMAGE" \
    -f "$SELF/ci-local/Containerfile" "$SELF/ci-local" > "$OUT/image-build.log" 2>&1 || { tail -20 "$OUT/image-build.log"; die "fallo al construir la imagen"; }
fi

# --- helpers de contenedor --------------------------------------------------------------------------------------------------
COMMON_ENV=(-e GITHUB_WORKSPACE=/work -e RUNNER_TEMP=/runner-temp -e CI_LOCAL_RUN_ID="$RUN_ID" -e CI_LOCAL_SHA="$SHA"
  -e CI_LOCAL_WORKFLOW=/work/standar-ai-os/.github/workflows/ci.yml -e CARGO_BUILD_JOBS="$BUILD_JOBS")
SRC_MOUNTS=(-v "$GITDIR:/src/os.git:ro" -v "$GATEWAY_REPO:/src/gateway:ro" -v "$AGENTS_REPO:/src/agents:ro" -v "$SELF:/ci-local:ro")
CREATED_PODS=()
finish_cleanup() { if [ "$KEEP" = 0 ]; then for p in ${CREATED_PODS[@]+"${CREATED_PODS[@]}"}; do podman pod rm -f "$p" >/dev/null 2>&1 || true; done; fi; }
trap finish_cleanup EXIT

matrix_cmd() { podman run --rm -v "$OUT/ci.yml:/ci.yml:ro" -v "$SELF:/ci-local:ro" -e CI_LOCAL_WORKFLOW=/ci.yml "$IMAGE" python3 /ci-local/ci-local-steps.py "$@"; }

# --- job build-tests ---------------------------------------------------------------------------------------------------------
if [ -z "$BINS" ]; then
  say "job build-tests (compila una vez con CARGO_BUILD_JOBS=$BUILD_JOBS; volumenes $VOL_TARGET / $VOL_CARGO)"
  podman volume exists "$VOL_TARGET" || podman volume create --label "$OWNER_LABEL" "$VOL_TARGET" >/dev/null
  podman volume exists "$VOL_CARGO" || podman volume create --label "$OWNER_LABEL" "$VOL_CARGO" >/dev/null
  mkdir -p "$OUT/build/temp"
  t0=$(date +%s)
  podman run --rm --label "ci-local.run-id=$RUN_ID" --label "$OWNER_LABEL" --name "ci-local-$RUN_ID-build" "${COMMON_ENV[@]}" -e CARGO_HOME=/cargo-home "${SRC_MOUNTS[@]}" \
    -v "$VOL_TARGET:/work/standar-ai-os/target" -v "$VOL_CARGO:/cargo-home" -v "$OUT/build/temp:/runner-temp" -w / "$IMAGE" \
    bash -c 'bash /ci-local/ci-local/prep-ws.sh "$0" "$1" "$2" && python3 /ci-local/ci-local-steps.py run --job build-tests --skip "Free runner disk space"' \
    "$SHA" "$GW_SHA" "$AG_SHA" > "$OUT/build/job.log" 2>&1
  rc=$?
  BUILD_SECS=$(( $(date +%s) - t0 ))
  if [ "$rc" -ne 0 ]; then tail -40 "$OUT/build/job.log"; die "build-tests fallo (rc=$rc, ${BUILD_SECS}s); log: $OUT/build/job.log"; fi
  BINS=$OUT/build/temp/aios-test-bins.tar.zst
  [ -f "$BINS" ] || die "build-tests no dejo aios-test-bins.tar.zst"
  say "build-tests ok en ${BUILD_SECS}s ($(du -h "$BINS" | cut -f1))"
else
  [ -f "$BINS" ] || die "no existe --bins $BINS"
  BUILD_SECS=0
fi
BINS=$(cd "$(dirname "$BINS")" && pwd)/$(basename "$BINS")
# El tar de binarios se valida antes de copiarlo a los shards (rutas, enlaces, tipos y, si se da, sha256). Nada se extrae aqui.
ci_local_verify_bins "$BINS" "$BINS_SHA" || die "el tar de binarios no pasa la verificacion: $BINS"
[ "$BUILD_ONLY" = 0 ] || { say "solo build: $BINS"; exit 0; }

# --- job test-integration (matriz de shards) ---------------------------------------------------------------------------------
PG_IMAGE=$(matrix_cmd service --job test-integration --name postgres | sed -n 's/^image=//p')
PG_PW=$(matrix_cmd service --job test-integration --name postgres | sed -n 's/^env\.POSTGRES_PASSWORD=//p')
podman image exists "$PG_IMAGE" || podman pull -q "$PG_IMAGE" >/dev/null || die "no puedo obtener $PG_IMAGE"
[ "${#SHARDS[@]}" -gt 0 ] || while read -r s; do SHARDS+=("$s"); done < <(matrix_cmd matrix --job test-integration --key shard)
ALL=$(matrix_cmd matrix --job test-integration --key shard | wc -l | tr -d ' ')
PARTIAL=0; { [ "${#SHARDS[@]}" -lt "$ALL" ] || [ -n "$ONLY" ]; } && PARTIAL=1
say "shards: ${SHARDS[*]} de $ALL (en paralelo: $JOBS)${ONLY:+; solo pruebas con '$ONLY'}"

run_shard() {
  local n=$1 pod="ci-local-$RUN_ID-s$1" d="$OUT/shard-$1" t0; t0=$(date +%s)
  mkdir -p "$d/temp/bins"; cp "$BINS" "$d/temp/bins/aios-test-bins.tar.zst"
  podman pod create --name "$pod" --label "ci-local.run-id=$RUN_ID" --label "$OWNER_LABEL" >/dev/null
  podman run -d --pod "$pod" --name "$pod-pg" -e "POSTGRES_PASSWORD=$PG_PW" --health-cmd pg_isready --health-interval 5s \
    --health-timeout 5s --health-retries 5 "$PG_IMAGE" >/dev/null
  local up=0 i; for i in $(seq 1 60); do podman exec "$pod-pg" pg_isready -U postgres -q >/dev/null 2>&1 && { up=1; break; }; sleep 1; done
  if [ "$up" = 0 ]; then echo "Postgres del shard $n no arranco" > "$d/job.log"; echo "$n 99 $(( $(date +%s) - t0 ))" >> "$OUT/.rc"; return; fi
  podman run --rm --pod "$pod" --name "$pod-runner" "${COMMON_ENV[@]}" ${ONLY:+-e "CI_LOCAL_TEST_PARALLEL_EXTRA=--only $ONLY"} \
    "${SRC_MOUNTS[@]}" -v "$d/temp:/runner-temp" -w / "$IMAGE" \
    bash -c 'bash /ci-local/ci-local/prep-ws.sh "$0" "$1" "$2" && python3 /ci-local/ci-local-steps.py run --job test-integration --matrix shard='"$n"' --skip "Free runner disk space"' \
    "$SHA" "$GW_SHA" "$AG_SHA" > "$d/job.log" 2>&1
  local rc=$?
  echo "$n $rc $(( $(date +%s) - t0 ))" >> "$OUT/.rc"
  [ "$KEEP" = 1 ] || podman pod rm -f "$pod" >/dev/null 2>&1
  rm -f "$d/temp/bins/aios-test-bins.tar.zst"
}
: > "$OUT/.rc"
for n in "${SHARDS[@]}"; do
  CREATED_PODS+=("ci-local-$RUN_ID-s$n")
  while [ "$(jobs -rp | wc -l | tr -d ' ')" -ge "$JOBS" ]; do sleep 3; done
  say "shard $n/$ALL: arrancando"
  run_shard "$n" &
done
wait

# --- resumen ------------------------------------------------------------------------------------------------------------------
: > "$OUT/summary.tsv"; : > "$OUT/failed-tests.txt"; bad=0; COUNTS=()
{
  echo "# ci-local: ${SHA:0:12} (gateway ${GW_SHA:0:12}, agents ${AG_SHA:0:12}, rust $RUST_VERSION)"
  echo; echo "| shard | estado | pasan | fallan | ignoradas | tiempo | detalle |"; echo "|---|---|---|---|---|---|---|"
} > "$OUT/summary.md"
for n in $(printf '%s\n' "${SHARDS[@]}" | sort -n); do
  d=$OUT/shard-$n; log=$d/temp/ci-logs/integration-shard-$n.log
  read -r _ rc secs < <(grep "^$n " "$OUT/.rc" | tail -1)
  rc=${rc:-?}; secs=${secs:-?}
  failstep=$(grep -E '^=== \[[0-9]+\] .*: FALLO' "$d/job.log" 2>/dev/null | head -1 | sed -E 's/^=== \[[0-9]+\] //; s/: FALLO.*//')
  if [ -f "$log" ] && grep -q 'recuento por crate' "$log"; then
    bash "$REPO/scripts/ci/ratchet.sh" counts "$log" "$d/counts.json" >/dev/null
    COUNTS+=(--counts "$d/counts.json")
    pass=$(jq .pass "$d/counts.json"); fail=$(jq .fail "$d/counts.json")
    ign=$(sed -n 's/.*ignoradas=\([0-9]*\).*/\1/p' "$log" | awk '{s+=$1} END{print s+0}')
    awk '/test-parallel: [0-9]+ FALLAN/{f=1; next} f && /^(::|===)/{f=0} f' "$log" | grep -v '^$' | sed "s/^/$n\t/" >> "$OUT/failed-tests.txt"
    state=OK; [ "$rc" = 0 ] || state=ROJO
    detail=${failstep:+paso: $failstep}
  else
    pass=0 fail=0 ign=0; state="SIN RESULTADOS"; detail="${failstep:-sin log de pruebas}: ver shard-$n/job.log"
  fi
  [ "$state" = OK ] || bad=1
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "$state" "$pass" "$fail" "$ign" "$secs" "$detail" >> "$OUT/summary.tsv"
  echo "| $n | $state | $pass | $fail | $ign | ${secs}s | $detail |" >> "$OUT/summary.md"
done
rm -f "$OUT/.rc"
{
  echo; echo "Tests rojos (shard<TAB>crate<TAB>prueba): $(wc -l < "$OUT/failed-tests.txt" | tr -d ' ') -> failed-tests.txt"
  [ -s "$OUT/failed-tests.txt" ] && sed 's/^/- /' "$OUT/failed-tests.txt"
} >> "$OUT/summary.md"

# --- ratchet (el mismo ratchet.sh que usa CI) --------------------------------------------------------------------------------
TREE=$OUT/ratchet-trees; rm -rf "$TREE"; mkdir -p "$TREE/os" "$TREE/gw" "$TREE/ag"
git -C "$REPO" archive "$SHA" | tar -x -C "$TREE/os"; git -C "$GATEWAY_REPO" archive "$GW_SHA" | tar -x -C "$TREE/gw"; git -C "$AGENTS_REPO" archive "$AG_SHA" | tar -x -C "$TREE/ag"
RATCHET_ARGS=(check --ratchet "$REPO/ci/ratchet.json" ${COUNTS[@]+"${COUNTS[@]}"} --repo standar-ai-os="$TREE/os" --repo standar-ai-gateway="$TREE/gw" --repo standar-agents="$TREE/ag")
[ "$PARTIAL" = 1 ] && RATCHET_ARGS+=(--partial)
bash "$REPO/scripts/ci/ratchet.sh" "${RATCHET_ARGS[@]}" > "$OUT/ratchet.txt" 2>&1; rrc=$?
rm -rf "$TREE"
{ echo; echo "Ratchet: $( [ "$rrc" = 0 ] && echo OK || echo ROJO )"; sed 's/^/    /' "$OUT/ratchet.txt"; } >> "$OUT/summary.md"
[ "$rrc" = 0 ] || bad=1

TOTAL=$(( $(date +%s) - START ))
echo; cat "$OUT/summary.md"; echo; say "tiempo total: ${TOTAL}s (build ${BUILD_SECS}s); salida: $OUT"
echo "total ${TOTAL}s build ${BUILD_SECS}s" >> "$OUT/summary.md"
if [ "$CLEAN" = 1 ]; then
  # Solo volumenes con la etiqueta de propiedad de este script y sin ningun contenedor que los monte (ci-local-lib.sh).
  for v in "$VOL_TARGET" "$VOL_CARGO"; do
    if ci_local_remove_volume "$v" ci-local.sh; then say "volumen $v borrado (verificado)"
    else say "AVISO: $v no se borra (ver arriba); si es tuyo, revisa los contenedores que lo montan"; bad=1; fi
  done
fi
exit "$bad"
