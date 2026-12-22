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

for env_candidate in /tmp/compactor.env /etc/compactor.env; do
    if [ -f "${env_candidate}" ]; then
        set -a
        # shellcheck disable=SC1090
        source "${env_candidate}"
        set +a
        break
    fi
done

TARGET_TABLE="${1:-}"
if [ -n "${TARGET_TABLE}" ] && [[ ! "${TARGET_TABLE}" =~ ^[a-zA-Z][a-zA-Z0-9_-]{0,63}(\.[a-zA-Z][a-zA-Z0-9_-]{0,63})?$ ]]; then
    echo "Error: Invalid TARGET_TABLE identifier '${TARGET_TABLE}'." >&2
    exit 1
fi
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
        CANDIDATE_SINK="${TARGET_TABLE}"
    else
        CANDIDATE_SINK="${TARGET_TABLE}_iceberg_sink"
    fi
    SINKS=$(query_risingwave "SELECT name FROM rw_catalog.rw_sinks WHERE name = '${CANDIDATE_SINK}' ORDER BY name;")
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
STEP_FAILED=0
echo "[*] Running Lakekeeper Iceberg compaction & delete-file cleanup..."
LK_ARGS=()
if [ -n "${TARGET_TABLE}" ]; then
    LK_ARGS=(--table "${TARGET_TABLE}")
fi
if [ -f /.dockerenv ] && command -v python3 >/dev/null 2>&1; then
    python3 "${SCRIPT_DIR}/compact_lakekeeper.py" ${LK_ARGS[@]+"${LK_ARGS[@]}"} || STEP_FAILED=1
else
    (
        cd "${ROOT_DIR}"
        docker compose exec -T compactor python3 /scripts/compact_lakekeeper.py ${LK_ARGS[@]+"${LK_ARGS[@]}"}
    ) || STEP_FAILED=1
fi

# Step 3: Run managed LanceDB compaction & old-version cleanup
# When TARGET_TABLE is provided, --skip-missing cleanly skips Iceberg-only tables.
echo "[*] Running managed LanceDB compaction & version pruning..."
LDB_ARGS=()
if [ -n "${TARGET_TABLE}" ]; then
    LDB_ARGS=(--table "${TARGET_TABLE}" --skip-missing)
fi
if [ -f /.dockerenv ] && command -v python3 >/dev/null 2>&1; then
    python3 "${SCRIPT_DIR}/compact_lancedb.py" ${LDB_ARGS[@]+"${LDB_ARGS[@]}"} || STEP_FAILED=1
else
    (
        cd "${ROOT_DIR}"
        docker compose exec -T compactor python3 /scripts/compact_lancedb.py ${LDB_ARGS[@]+"${LDB_ARGS[@]}"}
    ) || STEP_FAILED=1
fi

COMPLETED_TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
if [ "${STEP_FAILED}" -ne 0 ]; then
    echo "[$COMPLETED_TIMESTAMP] [ERROR] Compaction cycle completed with errors." >&2
    exit 1
fi
echo "[$COMPLETED_TIMESTAMP] [INFO] Compaction cycle complete."
