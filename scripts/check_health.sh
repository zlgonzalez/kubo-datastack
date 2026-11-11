#!/usr/bin/env bash
# ==============================================================================
# scripts/check_health.sh: Health & Observability Inspection for Generic Stack
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [ -f "${ROOT_DIR}/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/.env"
    set +a
fi

POSTGRES_USER="${POSTGRES_USER:-postgres}"
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-postgres}"
POSTGRES_DB="${POSTGRES_DB:-oltp}"

echo "=================================================================="
echo " Data Stack Health & Observability Status"
echo "=================================================================="

echo "=== [1/4] Docker Containers Status ==="
docker compose ps

echo -e "\n=== [2/4] PostgreSQL Logical Replication Slots ==="
docker compose exec -T postgres env PGPASSWORD="${POSTGRES_PASSWORD}" \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" \
    -c "SELECT slot_name, plugin, slot_type, active, wal_status FROM pg_replication_slots;" || true

echo -e "\n=== [3/4] Lakekeeper REST Catalog Endpoint ==="
if command -v curl >/dev/null 2>&1; then
    WH_PARAM="${LAKEKEEPER_WAREHOUSE:-lakehouse}"
    LAKEKEEPER_HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:8181/catalog/v1/config?warehouse=${WH_PARAM}" || echo "000")
    echo "Lakekeeper /catalog/v1/config HTTP Status: ${LAKEKEEPER_HTTP_CODE}"
fi

echo -e "\n=== [4/4] Dynamic Pipeline Registration Matrix ==="
python3 "${SCRIPT_DIR}/manage_pipeline.py" list-tables --schema all || true

echo -e "\n=================================================================="
echo " Observability Check Completed."
echo "=================================================================="
