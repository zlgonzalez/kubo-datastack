#!/usr/bin/env bash
# ==============================================================================
# Idempotent Context Engine DB + Apache AGE + role bootstrap wrapper.
# Validates CONTEXT_ENGINE_RW_PASSWORD and CONTEXT_ENGINE_RO_PASSWORD in env
# (failing fast when unset/empty) and lets PG16 `\getenv` read them directly
# without passing secrets on `psql` command-line argv.
# ==============================================================================
set -euo pipefail

ENABLE_CONTEXT_ENGINE="${ENABLE_CONTEXT_ENGINE:-true}"
if [ "${ENABLE_CONTEXT_ENGINE}" != "true" ]; then
    echo "Skipping Context Engine init (ENABLE_CONTEXT_ENGINE=${ENABLE_CONTEXT_ENGINE})."
    exit 0
fi

: "${CONTEXT_ENGINE_RW_PASSWORD:?CONTEXT_ENGINE_RW_PASSWORD must be set and non-empty}"
: "${CONTEXT_ENGINE_RO_PASSWORD:?CONTEXT_ENGINE_RO_PASSWORD must be set and non-empty}"

export CONTEXT_ENGINE_RW_PASSWORD
export CONTEXT_ENGINE_RO_PASSWORD

SQL_FILE="${CONTEXT_ENGINE_SQL_FILE:-/etc/postgresql/init-context-engine.sql}"
if [ ! -f "${SQL_FILE}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    SQL_FILE="${SCRIPT_DIR}/init-context-engine.sql"
fi

psql -v ON_ERROR_STOP=1 \
    --username "${POSTGRES_USER:-postgres}" \
    --dbname "${POSTGRES_DB:-oltp}" \
    -f "${SQL_FILE}"
