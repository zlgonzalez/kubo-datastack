#!/usr/bin/env bash
# ==============================================================================
# compact_telemetry.sh: Compacts telemetry Iceberg sinks & expires snapshots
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

echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [INFO] Triggering compaction for telemetry Iceberg sinks..."

query_risingwave() {
    local sql="$1"
    if command -v psql >/dev/null 2>&1; then
        psql -h "${RISINGWAVE_HOST:-localhost}" -p "${RISINGWAVE_PORT:-4566}" \
            -U "${RISINGWAVE_USER:-root}" -d "${RISINGWAVE_DB:-dev}" -t -A -c "${sql}"
    else
        (
            cd "${ROOT_DIR}"
            docker compose exec -T postgres psql -h risingwave -p 4566 \
                -U "${RISINGWAVE_USER:-root}" -d "${RISINGWAVE_DB:-dev}" -t -A -c "${sql}"
        )
    fi
}

SINKS=$(query_risingwave "SELECT name FROM rw_catalog.rw_sinks WHERE name IN ('iceberg_telemetry_sink', 'telemetry_telemetry_event_staging_iceberg_sink');")

if [ -z "${SINKS}" ]; then
    echo "No telemetry Iceberg sinks found; delegating to general compaction runner..."
    "${ROOT_DIR}/scripts/run_compaction.sh"
else
    for sink in ${SINKS}; do
        echo "[*] Compacting sink '${sink}'..."
        query_risingwave "VACUUM ${sink};"
    done
fi

echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [INFO] Telemetry compaction complete."
