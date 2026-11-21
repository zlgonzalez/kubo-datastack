#!/usr/bin/env bash
# ==============================================================================
# scripts/run_compaction.sh: Generic Iceberg Table Compaction Runner
# Dynamically discovers and compacts all active Iceberg sinks in RisingWave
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

if [ -f /etc/compactor.env ]; then
    set -a
    # shellcheck disable=SC1091
    source /etc/compactor.env
    set +a
fi

TARGET_TABLE="${1:-}"
RW_HOST="${RISINGWAVE_HOST:-localhost}"
RW_PORT="${RISINGWAVE_PORT:-4566}"
RW_USER="${RISINGWAVE_USER:-root}"
RW_DB="${RISINGWAVE_DB:-dev}"

query_risingwave() {
    local sql="$1"
    if command -v psql >/dev/null 2>&1; then
        psql -h "${RW_HOST}" -p "${RW_PORT}" \
            -U "${RW_USER}" -d "${RW_DB}" \
            -v ON_ERROR_STOP=1 -t -A -c "${sql}" </dev/null
    else
        (
            cd "${ROOT_DIR}"
            docker compose exec -T postgres psql -h risingwave -p 4566 \
                -U "${RW_USER}" -d "${RW_DB}" \
                -v ON_ERROR_STOP=1 -t -A -c "${sql}" </dev/null
        )
    fi
}

compact_sink() {
    local sink="$1"
    local err=""
    echo "[*] Running maintenance/compaction on '${sink}'..."
    if err=$(query_risingwave "VACUUM FULL ${sink};" 2>&1); then
        echo "✓ Full compaction completed for '${sink}'."
        return 0
    fi

    if echo "${err}" | grep -qiE "compactor|no iceberg compactor"; then
        if err=$(query_risingwave "VACUUM ${sink};" 2>&1); then
            echo "✓ Manifest rewrite & snapshot expiration completed for '${sink}'."
            return 0
        fi
    fi

    echo "Error maintaining '${sink}': ${err}" >&2
    return 1
}

TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
echo "[$TIMESTAMP] [INFO] Starting RisingWave Iceberg Compaction Runner..."

if [ -n "${TARGET_TABLE}" ]; then
    if [[ "${TARGET_TABLE}" == *_iceberg_sink ]]; then
        SINKS="${TARGET_TABLE}"
    else
        SINKS="${TARGET_TABLE}_iceberg_sink"
    fi
else
    SINKS=$(query_risingwave "SELECT name FROM rw_catalog.rw_sinks WHERE name LIKE '%_iceberg_sink' OR definition ILIKE '%connector = ''iceberg''%' ORDER BY name;")
fi

if [ -z "${SINKS}" ]; then
    echo "No active RisingWave Iceberg sinks found to vacuum."
else
    FAILED=0
    while IFS= read -r sink; do
        [ -z "${sink}" ] && continue
        compact_sink "${sink}" || FAILED=1
    done <<< "${SINKS}"
    if [ "${FAILED}" -ne 0 ]; then
        exit 1
    fi
fi

# Step 2: Run full Lakekeeper Iceberg compaction & dangling delete-file cleanup
# across all tables in the catalog (also clears stale delete-file counters left
# by RisingWave VACUUM FULL and compacts tables without active RisingWave sinks).
echo "[*] Running Lakekeeper Iceberg compaction & delete-file cleanup..."
LK_ARGS=()
if [ -n "${TARGET_TABLE}" ]; then
    LK_ARGS=(--table "${TARGET_TABLE}")
fi
if [ -f /.dockerenv ] && command -v python3 >/dev/null 2>&1; then
    python3 "${SCRIPT_DIR}/compact_lakekeeper.py" ${LK_ARGS[@]+"${LK_ARGS[@]}"}
else
    (
        cd "${ROOT_DIR}"
        docker compose exec -T compactor python3 /scripts/compact_lakekeeper.py ${LK_ARGS[@]+"${LK_ARGS[@]}"}
    )
fi

COMPLETED_TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
echo "[$COMPLETED_TIMESTAMP] [INFO] Compaction cycle complete."
