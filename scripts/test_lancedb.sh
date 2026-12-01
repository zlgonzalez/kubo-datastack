#!/usr/bin/env bash
# ==============================================================================
# scripts/test_lancedb.sh: End-to-End Managed LanceDB Verification Suite
# Validates storage bootstrap, declarative table creation, multi-batch writes,
# FTS/vector indexing, hybrid retrieval, compaction parity, and cleanup.
# Automatically uses host Python when lancedb+pyarrow are installed, or falls
# back to the running compactor container.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

PYTHON_BIN="${PYTHON_BIN:-python3}"

if [ -f "${ROOT_DIR}/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/.env"
    set +a
fi

USE_CONTAINER=false
if ! "${PYTHON_BIN}" -c "import lancedb, pyarrow" >/dev/null 2>&1; then
    USE_CONTAINER=true
fi

run_manage() {
    if [ "${USE_CONTAINER}" = true ]; then
        docker compose exec -T compactor python3 /scripts/manage_lancedb.py "$@"
    else
        "${PYTHON_BIN}" "${SCRIPT_DIR}/manage_lancedb.py" "$@"
    fi
}

run_seed() {
    if [ "${USE_CONTAINER}" = true ]; then
        docker compose exec -T compactor python3 /examples/lancedb/seed_sample.py "$@"
    else
        "${PYTHON_BIN}" "${ROOT_DIR}/examples/lancedb/seed_sample.py" "$@"
    fi
}

if [ "${USE_CONTAINER}" = true ]; then
    SAMPLE_SCHEMA="/examples/lancedb/sample_documents.schema.json"
else
    SAMPLE_SCHEMA="${ROOT_DIR}/examples/lancedb/sample_documents.schema.json"
fi
SAMPLE_TABLE="sample_documents"

READ_PID=""
cleanup() {
    if [ -n "${READ_PID}" ] && kill -0 "${READ_PID}" 2>/dev/null; then
        kill "${READ_PID}" 2>/dev/null || true
        wait "${READ_PID}" 2>/dev/null || true
    fi
    run_manage drop-table --table "${SAMPLE_TABLE}" --if-exists >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "=== [1/7] Ensuring Managed LanceDB Storage ==="
run_manage ensure-storage

echo "=== [2/7] Creating Table from Declarative JSON Schema ==="
run_manage create-table --schema "${SAMPLE_SCHEMA}" --mode overwrite

echo "=== [3/7] Seeding Multi-Batch Sample Documents ==="
run_seed seed --table "${SAMPLE_TABLE}"

echo "=== [4/7] Creating FTS & Vector Indexes ==="
run_manage create-index --table "${SAMPLE_TABLE}" --kind fts --column text --replace
run_manage create-index --table "${SAMPLE_TABLE}" --kind vector --column vector --metric cosine --replace

echo "=== [5/7] Verifying Vector + FTS + Hybrid Search & Table Inspection ==="
run_seed verify --table "${SAMPLE_TABLE}"
run_manage inspect-table --table "${SAMPLE_TABLE}"

echo "=== [6/7] Running Compaction with Concurrent Read & Old-Version Pruning ==="
run_seed verify --table "${SAMPLE_TABLE}" &
READ_PID=$!
run_manage compact-table --table "${SAMPLE_TABLE}" --older-than-days 7
wait "${READ_PID}"
READ_PID=""
run_manage compact-table --table "${SAMPLE_TABLE}" --older-than-days 0
run_seed verify --table "${SAMPLE_TABLE}"

echo "=== [7/7] Dropping Sample Table & Verifying Cleanup ==="
run_manage drop-table --table "${SAMPLE_TABLE}"
run_manage drop-table --table "${SAMPLE_TABLE}" --if-exists

echo "✓ Managed LanceDB end-to-end verification PASSED."
