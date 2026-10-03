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

TARGET_TABLE="${1:-}"

TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
echo "[$TIMESTAMP] [INFO] Starting RisingWave Iceberg Compaction Runner..."

if [ -n "${TARGET_TABLE}" ]; then
    python3 "${SCRIPT_DIR}/manage_pipeline.py" compact-table --table "${TARGET_TABLE}"
else
    # Compact all active Iceberg sinks
    python3 "${SCRIPT_DIR}/manage_pipeline.py" compact-table
fi

COMPLETED_TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
echo "[$COMPLETED_TIMESTAMP] [INFO] Compaction cycle complete."
