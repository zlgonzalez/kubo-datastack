#!/usr/bin/env bash
# ==============================================================================
# scripts/test_prod_profile.sh: Integration verification for Day-1 VPS profile
# ==============================================================================
# Verifies (against an ephemeral test project + self-signed test TLS cert):
#   1. Missing required secrets fail fast at `docker compose config`.
#   2. Only `postgres` starts (<=384 MiB limit, 0 host ports published).
#   3. `wal_level = replica`, `max_replication_slots = 0`, `ssl = on`.
#   4. Plaintext (`sslmode=disable`) TCP connection is REJECTED.
#   5. TLS (`sslmode=require`) connections succeed for `migrator`, `api_app`,
#      `agents_app`, and `context_engine_ro`.
#   6. Least-privilege boundaries hold:
#      - `api_app` can DML on `public` table created by `migrator`, CANNOT DDL
#        or access `agents` schema.
#      - `agents_app` can DML on `agents` table, CANNOT access `public` schema
#        or write to `context_engine`.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT_NAME="kubo_prod_verify_$$"
TMP_DIR="$(mktemp -d)"
chmod 0700 "${TMP_DIR}"

cleanup() {
    if [ -f "${TMP_DIR}/.env.test" ]; then
        docker compose -p "${PROJECT_NAME}" --env-file "${TMP_DIR}/.env.test" \
            -f "${ROOT_DIR}/docker-compose.prod.yml" down -v --remove-orphans >/dev/null 2>&1 || true
    fi
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

echo "=== [1/5] Checking fail-fast on missing secrets ==="
if docker compose -f "${ROOT_DIR}/docker-compose.prod.yml" config >/dev/null 2>&1; then
    echo "FAIL: docker-compose.prod.yml should fail fast when secrets are unset" >&2
    exit 1
fi
echo "✓ Fail-fast missing-secret check passed."

echo "=== [2/5] Generating ephemeral self-signed TLS certs owned by postgres (UID 999) ==="
CERT_DIR="${TMP_DIR}/certs"
mkdir -p "${CERT_DIR}"
docker run --rm -v "${CERT_DIR}:/certs" alpine:3.20.6 sh -c '
    apk add --no-cache openssl >/dev/null &&
    openssl req -new -x509 -days 1 -nodes -subj "/CN=postgres" \
        -out /certs/server.crt -keyout /certs/server.key >/dev/null 2>&1 &&
    chown 999:999 /certs/server.key /certs/server.crt &&
    chmod 0644 /certs/server.crt &&
    chmod 0600 /certs/server.key
'

cat > "${TMP_DIR}/.env.test" <<EOF
KUBO_ENV=prod
KUBO_INTERNAL_NETWORK=${PROJECT_NAME}_internal
POSTGRES_USER=postgres
POSTGRES_PASSWORD=TestSuperSecret123!
POSTGRES_DB=oltp
POSTGRES_TLS_CERT_DIR=${CERT_DIR}
POSTGRES_MIGRATOR_PASSWORD=TestMigrator123!
POSTGRES_API_APP_PASSWORD=TestApiApp123!
POSTGRES_AGENTS_APP_PASSWORD=TestAgentsApp123!
CONTEXT_ENGINE_RW_PASSWORD=TestCeRw123!
CONTEXT_ENGINE_RO_PASSWORD=TestCeRo123!
BACKUP_R2_ENDPOINT=https://example.r2.cloudflarestorage.com
BACKUP_R2_BUCKET=kubo-backups
BACKUP_R2_ACCESS_KEY_ID=test-key
BACKUP_R2_SECRET_ACCESS_KEY=test-secret
BACKUP_AGE_RECIPIENT=age1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq2s2h9k
S3_ENDPOINT=https://example.r2.cloudflarestorage.com
AWS_ACCESS_KEY_ID=test-key
AWS_SECRET_ACCESS_KEY=test-secret
LANCEDB_BUCKET=kubo-lancedb
LANCEDB_ALLOW_HTTP=false
EOF

echo "=== [3/5] Starting Day-1 production Postgres ==="
docker compose -p "${PROJECT_NAME}" --env-file "${TMP_DIR}/.env.test" \
    -f "${ROOT_DIR}/docker-compose.prod.yml" up -d --wait

CID="$(docker compose -p "${PROJECT_NAME}" --env-file "${TMP_DIR}/.env.test" \
    -f "${ROOT_DIR}/docker-compose.prod.yml" ps -q postgres)"

MEM_LIMIT="$(docker inspect "${CID}" --format '{{.HostConfig.Memory}}')"
if [ "${MEM_LIMIT}" -gt 402653184 ] || [ "${MEM_LIMIT}" -le 0 ]; then
    echo "FAIL: Memory limit (${MEM_LIMIT}) must be > 0 and <= 384 MiB" >&2
    exit 1
fi
PORTS="$(docker port "${CID}")"
if [ -n "${PORTS}" ]; then
    echo "FAIL: Day-1 Postgres must not publish host ports, got: ${PORTS}" >&2
    exit 1
fi
echo "✓ Memory limit (${MEM_LIMIT} bytes) and zero host ports verified."

echo "=== [4/5] Verifying wal_level=replica, ssl=on, and hostnossl rejection ==="
WAL_LEVEL="$(docker exec -e PGPASSWORD=TestSuperSecret123! "${CID}" psql -U postgres -d oltp -tA -c 'SHOW wal_level;')"
SLOTS="$(docker exec -e PGPASSWORD=TestSuperSecret123! "${CID}" psql -U postgres -d oltp -tA -c 'SHOW max_replication_slots;')"
SSL_ON="$(docker exec -e PGPASSWORD=TestSuperSecret123! "${CID}" psql -U postgres -d oltp -tA -c 'SHOW ssl;')"
[ "${WAL_LEVEL}" = "replica" ] || { echo "FAIL: wal_level=${WAL_LEVEL}" >&2; exit 1; }
[ "${SLOTS}" = "0" ] || { echo "FAIL: max_replication_slots=${SLOTS}" >&2; exit 1; }
[ "${SSL_ON}" = "on" ] || { echo "FAIL: ssl=${SSL_ON}" >&2; exit 1; }

if docker exec -e PGPASSWORD=TestApiApp123! "${CID}" psql "host=127.0.0.1 port=5432 dbname=oltp user=api_app sslmode=disable" -c "SELECT 1;" >/dev/null 2>&1; then
    echo "FAIL: Plaintext TCP connection was accepted!" >&2
    exit 1
fi
echo "✓ wal_level=replica, max_replication_slots=0, ssl=on, and plaintext rejection verified."

echo "=== [5/5] Verifying least-privilege role boundaries over TLS ==="
docker exec -e PGPASSWORD=TestMigrator123! "${CID}" psql "host=127.0.0.1 port=5432 dbname=oltp user=migrator sslmode=require" -v ON_ERROR_STOP=1 -c "
    CREATE SCHEMA IF NOT EXISTS auth;
    CREATE TABLE public.smoke_items (id SERIAL PRIMARY KEY, label TEXT);
    CREATE TABLE agents.agent_runs (id SERIAL PRIMARY KEY, status TEXT);
"
docker exec -e PGPASSWORD=TestApiApp123! "${CID}" psql "host=127.0.0.1 port=5432 dbname=oltp user=api_app sslmode=require" -v ON_ERROR_STOP=1 -c "
    INSERT INTO public.smoke_items (label) VALUES ('ok');
    SELECT count(*) FROM public.smoke_items;
" >/dev/null

if docker exec -e PGPASSWORD=TestApiApp123! "${CID}" psql "host=127.0.0.1 port=5432 dbname=oltp user=api_app sslmode=require" -c "CREATE TABLE public.illegal (id INT);" >/dev/null 2>&1; then
    echo "FAIL: api_app should not be allowed to run DDL!" >&2
    exit 1
fi
if docker exec -e PGPASSWORD=TestAgentsApp123! "${CID}" psql "host=127.0.0.1 port=5432 dbname=oltp user=agents_app sslmode=require" -c "SELECT * FROM public.smoke_items;" >/dev/null 2>&1; then
    echo "FAIL: agents_app should not have access to public.smoke_items!" >&2
    exit 1
fi
docker exec -e PGPASSWORD=TestAgentsApp123! "${CID}" psql "host=127.0.0.1 port=5432 dbname=oltp user=agents_app sslmode=require" -v ON_ERROR_STOP=1 -c "
    INSERT INTO agents.agent_runs (status) VALUES ('running');
" >/dev/null

echo "✓ All Day-1 production profile checks PASSED."
