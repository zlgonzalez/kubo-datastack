#!/usr/bin/env bash
# ==============================================================================
# scripts/check_health.sh: Health & Observability Inspection for Generic Stack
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

echo "=================================================================="
echo " Data Stack Health & Observability Status"
echo "=================================================================="

echo "=== [1/5] Docker Containers Status ==="
docker compose ps

echo -e "\n=== [2/5] PostgreSQL Logical Replication Slots ==="
docker compose exec -T postgres env PGPASSWORD="${POSTGRES_PASSWORD}" \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" \
    -c "SELECT slot_name, plugin, slot_type, active, wal_status FROM pg_replication_slots;" || true

echo -e "\n=== [3/5] Lakekeeper REST Catalog Endpoint ==="
if command -v curl >/dev/null 2>&1; then
    WH_PARAM="${LAKEKEEPER_WAREHOUSE:-lakehouse}"
    LAKEKEEPER_HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:8181/catalog/v1/config?warehouse=${WH_PARAM}" || echo "000")
    echo "Lakekeeper /catalog/v1/config HTTP Status: ${LAKEKEEPER_HTTP_CODE}"
fi

echo -e "\n=== [4/5] Dynamic Pipeline Registration Matrix ==="
python3 "${SCRIPT_DIR}/manage_pipeline.py" list-tables --schema all || true

echo -e "\n=== [5/5] Managed LanceDB Storage & Tables ==="
run_manage_lancedb ensure-storage || true
run_manage_lancedb list-tables || true

echo -e "\n=================================================================="
echo " Observability Check Completed."
echo "=================================================================="
