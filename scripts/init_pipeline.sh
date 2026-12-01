#!/usr/bin/env bash
# ==============================================================================
# scripts/init_pipeline.sh: Initialize Generic CDC Base Infrastructure
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

if [ -f "${ROOT_DIR}/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/.env"
    set +a
fi

POSTGRES_USER="${POSTGRES_USER:-postgres}"
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-postgres}"
POSTGRES_DB="${POSTGRES_DB:-oltp}"

run_manage_lancedb() {
    if python3 -c "import lancedb, pyarrow" >/dev/null 2>&1; then
        python3 "${SCRIPT_DIR}/manage_lancedb.py" "$@"
    else
        docker compose exec -T compactor python3 /scripts/manage_lancedb.py "$@"
    fi
}

echo "=== [1/3] Initializing PostgreSQL CDC Base Infrastructure ==="
docker compose exec -T postgres env PGPASSWORD="${POSTGRES_PASSWORD}" \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" < "${ROOT_DIR}/sql/00_init_cdc_infrastructure.sql"
echo "✓ Base CDC infrastructure and publication initialized."

echo "=== [2/3] Auto-Synchronizing Existing Application Tables ==="
python3 "${SCRIPT_DIR}/manage_pipeline.py" sync-all --schema all

echo "=== [3/3] Ensuring Managed LanceDB Storage ==="
run_manage_lancedb ensure-storage

echo "=================================================================="
echo "✓ Pipeline initialization complete!"
echo "  Applications can now register new tables at any time using:"
echo "    make register-table TABLE=<table_name>"
echo "  Or automatically sync all new tables using:"
echo "    make sync-all"
echo "=================================================================="
