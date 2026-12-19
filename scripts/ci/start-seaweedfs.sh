#!/usr/bin/env bash
# CI: arranca SeaweedFS (API S3) en un contenedor efimero, crea el bucket y exporta AIOS_S3_* a $GITHUB_ENV.
# Con diagnostico: si el contenedor muere o no responde, imprime `docker logs` y un ::error accionable (antes el fallo era un
# `curl` mudo con exit 7: el flag `-volumeSizeLimitMB` no existe en `weed server`, es `-master.volumeSizeLimitMB`).
# Uso: start-seaweedfs.sh   (requiere docker, curl >= 7.75 con --aws-sigv4, openssl; RUNNER_TEMP o TMPDIR)
set -euo pipefail
IMAGE=${SEAWEED_IMAGE:-chrislusf/seaweedfs:4.53}
PORT=${SEAWEED_PORT:-8333}
NAME=${SEAWEED_NAME:-aios-seaweed}
tmp=${RUNNER_TEMP:-${TMPDIR:-/tmp}}
ak=$(openssl rand -hex 10); sk=$(openssl rand -hex 16)
echo "::add-mask::$ak"; echo "::add-mask::$sk"
umask 077
printf '{"identities":[{"name":"ci","credentials":[{"accessKey":"%s","secretKey":"%s"}],"actions":["Admin","Read","Write","List","Tagging"]}]}\n' "$ak" "$sk" > "$tmp/s3.json"
chmod 644 "$tmp/s3.json"
fail() {
  echo "::group::docker logs $NAME"; docker logs "$NAME" 2>&1 | tail -60 || true; echo "::endgroup::"
  echo "::error title=SeaweedFS no arranco::$1 | Reproducir en local: docker run --rm $IMAGE server -dir=/data -s3 -master.volumeSizeLimitMB=64 (mira el flag invalido o el puerto en uso) | Ver docker logs arriba"
  exit 1
}
docker run -d --name "$NAME" -p "127.0.0.1:$PORT:8333" \
  -v "$tmp/s3.json:/etc/seaweedfs/s3.json:ro" --tmpfs /data:rw,size=1g \
  "$IMAGE" server -dir=/data -s3 -s3.port=8333 -s3.config=/etc/seaweedfs/s3.json -master.volumeSizeLimitMB=64 > /dev/null
up=0
for _ in $(seq 1 60); do
  [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)" = true ] || fail "el contenedor se detuvo"
  if curl -sf -o /dev/null --aws-sigv4 "aws:amz:us-east-1:s3" -u "$ak:$sk" "http://127.0.0.1:$PORT/"; then up=1; break; fi
  sleep 1
done
[ "$up" = 1 ] || fail "S3 no respondio en 60 s"
curl -sf -o /dev/null -X PUT --aws-sigv4 "aws:amz:us-east-1:s3" -u "$ak:$sk" "http://127.0.0.1:$PORT/aios-ci-cas" || fail "no se pudo crear el bucket aios-ci-cas"
{
  echo "AIOS_S3_ENDPOINT=http://127.0.0.1:$PORT"
  echo "AIOS_S3_BUCKET=aios-ci-cas"
  echo "AIOS_S3_REGION=us-east-1"
  echo "AIOS_S3_ACCESS_KEY=$ak"
  echo "AIOS_S3_SECRET_KEY=$sk"
} >> "${GITHUB_ENV:-/dev/null}"
echo "SeaweedFS listo en 127.0.0.1:$PORT (bucket aios-ci-cas)"
