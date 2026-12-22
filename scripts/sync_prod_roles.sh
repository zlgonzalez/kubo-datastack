#!/usr/bin/env bash
# ==============================================================================
# scripts/sync_prod_roles.sh: Idempotently sync/rotate Day-1 production DB roles
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${ENV_PROD:-${ROOT_DIR}/.env.prod}"
COMPOSE_ENV_ARGS=()

if [ -f "${ENV_FILE}" ]; then
    set -a
    # shellcheck disable=SC1090
    source "${ENV_FILE}"
    set +a
    COMPOSE_ENV_ARGS=(--env-file "${ENV_FILE}")
fi

: "${POSTGRES_USER:?POSTGRES_USER is required}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}"
: "${POSTGRES_DB:?POSTGRES_DB is required}"
: "${POSTGRES_MIGRATOR_PASSWORD:?POSTGRES_MIGRATOR_PASSWORD is required}"
: "${POSTGRES_API_APP_PASSWORD:?POSTGRES_API_APP_PASSWORD is required}"
: "${POSTGRES_AGENTS_APP_PASSWORD:?POSTGRES_AGENTS_APP_PASSWORD is required}"
: "${CONTEXT_ENGINE_RW_PASSWORD:?CONTEXT_ENGINE_RW_PASSWORD is required}"
: "${CONTEXT_ENGINE_RO_PASSWORD:?CONTEXT_ENGINE_RO_PASSWORD is required}"

export PGPASSWORD="${POSTGRES_PASSWORD}"
export CONTEXT_ENGINE_RW_PASSWORD CONTEXT_ENGINE_RO_PASSWORD
export POSTGRES_MIGRATOR_PASSWORD POSTGRES_API_APP_PASSWORD POSTGRES_AGENTS_APP_PASSWORD

echo "=== Syncing Context Engine roles ==="
docker compose "${COMPOSE_ENV_ARGS[@]}" -f "${ROOT_DIR}/docker-compose.prod.yml" exec -T \
    -e PGPASSWORD \
    -e CONTEXT_ENGINE_RW_PASSWORD \
    -e CONTEXT_ENGINE_RO_PASSWORD \
    postgres bash /docker-entrypoint-initdb.d/02-init-context-engine.sh

echo "=== Syncing Day-1 service roles (migrator, api_app, agents_app) ==="
docker compose "${COMPOSE_ENV_ARGS[@]}" -f "${ROOT_DIR}/docker-compose.prod.yml" exec -T \
    -e PGPASSWORD \
    -e POSTGRES_MIGRATOR_PASSWORD \
    -e POSTGRES_API_APP_PASSWORD \
    -e POSTGRES_AGENTS_APP_PASSWORD \
    postgres bash /docker-entrypoint-initdb.d/05-init-prod-roles.sh

echo "✓ Production roles synchronized."
