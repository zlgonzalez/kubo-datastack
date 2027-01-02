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

ENABLE_CONTEXT_ENGINE="${ENABLE_CONTEXT_ENGINE:-false}"
export PGPASSWORD="${POSTGRES_PASSWORD}"
export ENABLE_CONTEXT_ENGINE
export POSTGRES_MIGRATOR_PASSWORD POSTGRES_API_APP_PASSWORD POSTGRES_AGENTS_APP_PASSWORD

if [ "${ENABLE_CONTEXT_ENGINE}" = "true" ]; then
    : "${CONTEXT_ENGINE_RW_PASSWORD:?CONTEXT_ENGINE_RW_PASSWORD is required when ENABLE_CONTEXT_ENGINE=true}"
    : "${CONTEXT_ENGINE_RO_PASSWORD:?CONTEXT_ENGINE_RO_PASSWORD is required when ENABLE_CONTEXT_ENGINE=true}"
    export CONTEXT_ENGINE_RW_PASSWORD CONTEXT_ENGINE_RO_PASSWORD

    echo "=== Syncing Context Engine roles ==="
    docker compose "${COMPOSE_ENV_ARGS[@]}" -f "${ROOT_DIR}/docker-compose.prod.yml" exec -T \
        -e PGPASSWORD \
        -e ENABLE_CONTEXT_ENGINE \
        -e CONTEXT_ENGINE_RW_PASSWORD \
        -e CONTEXT_ENGINE_RO_PASSWORD \
        postgres bash /docker-entrypoint-initdb.d/02-init-context-engine.sh
else
    echo "=== Skipping Context Engine roles (ENABLE_CONTEXT_ENGINE=${ENABLE_CONTEXT_ENGINE}) ==="
fi

echo "=== Syncing Day-1 service roles (migrator, api_app, agents_app) ==="
docker compose "${COMPOSE_ENV_ARGS[@]}" -f "${ROOT_DIR}/docker-compose.prod.yml" exec -T \
    -e PGPASSWORD \
    -e POSTGRES_MIGRATOR_PASSWORD \
    -e POSTGRES_API_APP_PASSWORD \
    -e POSTGRES_AGENTS_APP_PASSWORD \
    postgres bash /docker-entrypoint-initdb.d/05-init-prod-roles.sh

echo "✓ Production roles synchronized."
