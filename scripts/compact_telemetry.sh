#!/usr/bin/env bash
# ==============================================================================
# compact_telemetry.sh: Compacts telemetry.events Iceberg table & expires partitions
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

echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [INFO] Triggering compaction for telemetry.events..."
"${ROOT_DIR}/scripts/run_compaction.sh" "telemetry.events"
echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [INFO] Telemetry compaction complete."
