#!/usr/bin/env bash
# ==============================================================================
# scripts/run_lancedb_compaction_job.sh: One-Shot Daily Production LanceDB Job
# ==============================================================================
# Enforces HTTPS-only Cloudflare R2 access (LANCEDB_ALLOW_HTTP=false) and bucket
# isolation before invoking scripts/compact_lancedb.py, then exits immediately so
# zero idle compactor memory remains resident on the 4 GB VPS.
# ==============================================================================
set -euo pipefail

fail_config() {
    echo "CONFIG ERROR: $1" >&2
    exit 2
}

: "${S3_ENDPOINT:?S3_ENDPOINT is required}"
: "${AWS_ACCESS_KEY_ID:?AWS_ACCESS_KEY_ID is required}"
: "${AWS_SECRET_ACCESS_KEY:?AWS_SECRET_ACCESS_KEY is required}"

LANCEDB_BUCKET="${LANCEDB_BUCKET:-kubo-lancedb}"
LANCEDB_URI="${LANCEDB_URI:-}"
LANCEDB_ALLOW_HTTP="${LANCEDB_ALLOW_HTTP:-false}"
BACKUP_R2_BUCKET="${BACKUP_R2_BUCKET:-kubo-backups}"
S3_BUCKET="${S3_BUCKET:-}"

EFFECTIVE_BUCKET="${LANCEDB_BUCKET}"
if [ -n "${LANCEDB_URI}" ]; then
    case "${LANCEDB_URI}" in
        s3://*)
            uri_no_scheme="${LANCEDB_URI#s3://}"
            EFFECTIVE_BUCKET="${uri_no_scheme%%/*}"
            ;;
        *)
            fail_config "Production LANCEDB_URI must use s3:// scheme (got '${LANCEDB_URI}')"
            ;;
    esac
fi

if [ "${LANCEDB_ALLOW_HTTP}" != "false" ]; then
    fail_config "Production LanceDB compaction requires LANCEDB_ALLOW_HTTP=false (got '${LANCEDB_ALLOW_HTTP}')"
fi

case "${S3_ENDPOINT}" in
    https://*) ;;
    *) fail_config "Production S3_ENDPOINT must use https:// (got '${S3_ENDPOINT}')" ;;
esac

if [ -z "${EFFECTIVE_BUCKET}" ] || [ "${EFFECTIVE_BUCKET}" = "${BACKUP_R2_BUCKET}" ] || { [ -n "${S3_BUCKET}" ] && [ "${EFFECTIVE_BUCKET}" = "${S3_BUCKET}" ]; }; then
    fail_config "Effective LanceDB bucket ('${EFFECTIVE_BUCKET}') must be non-empty and isolated from BACKUP_R2_BUCKET and S3_BUCKET"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "=== Starting one-shot LanceDB compaction (bucket=${LANCEDB_BUCKET}, retention=${LANCEDB_RETENTION_DAYS:-7}d) ==="
exec python3 "${SCRIPT_DIR}/compact_lancedb.py" "$@"
