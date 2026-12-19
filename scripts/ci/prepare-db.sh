#!/usr/bin/env bash
# CI: prepara la base de validacion sobre el Postgres local (servicio del job): crea la base con el comentario
# `aios-validation` (guarda del testkit), aplica bootstrap + todas las migraciones con aios-db-admin y fija
# contraseñas aleatorias a los roles (las URL de AIOS_DB_* las usan). Exporta el entorno a $GITHUB_ENV.
# Requiere PG_PASSWORD (contraseña de `postgres`) y psql/openssl. Solo para CI (Postgres efimero, nada persiste).
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${PG_PASSWORD:?falta PG_PASSWORD}"
DB=aios_ci_validation
HOSTPORT=127.0.0.1:5432
export PGPASSWORD="$PG_PASSWORD"
psql -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -p 5432 -U postgres -d postgres -c "CREATE DATABASE $DB"
psql -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -p 5432 -U postgres -d postgres -c "COMMENT ON DATABASE $DB IS 'aios-validation'"
# AIOS_PREBUILT=1 (shards de test-integration): el binario viene del artefacto de build-tests, sin compilar.
[ "${AIOS_PREBUILT:-}" = 1 ] && [ -x target/debug/aios-db-admin ] || cargo build --locked -q -p aios-db --bin aios-db-admin
ADMIN_URL="postgres://postgres:${PG_PASSWORD}@${HOSTPORT}/${DB}"
AIOS_DB_ADMIN_URL="$ADMIN_URL" target/debug/aios-db-admin bootstrap
AIOS_DB_ADMIN_URL="$ADMIN_URL" target/debug/aios-db-admin migrate
ROLE_PW=$(openssl rand -hex 12)
echo "::add-mask::$ROLE_PW"
for role in aios_core aios_migrator aios_console aios_dispatcher aios_exporter gateway_rw gateway_maint; do
  psql -X -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -p 5432 -U postgres -d "$DB" -c "ALTER ROLE $role PASSWORD '$ROLE_PW'"
done
emit() { if [ -n "${GITHUB_ENV:-}" ]; then echo "$1" >> "$GITHUB_ENV"; else echo "export $1"; fi; }
emit "AIOS_ENV=test"
emit "AIOS_VALIDATION_DB_NAME=$DB"
emit "AIOS_DB_ADMIN_URL=$ADMIN_URL"
emit "AIOS_DB_CORE_URL=postgres://aios_core:${ROLE_PW}@${HOSTPORT}/${DB}"
emit "AIOS_DB_MIGRATOR_URL=postgres://aios_migrator:${ROLE_PW}@${HOSTPORT}/${DB}"
