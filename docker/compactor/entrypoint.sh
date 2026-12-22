#!/usr/bin/env bash
set -euo pipefail

umask 077
ENV_FILE="/tmp/compactor.env"
CRONTAB_FILE="/tmp/compactor.crontab"
: > "${ENV_FILE}"
chmod 0600 "${ENV_FILE}"

write_env() {
    local key="$1"
    local val="$2"
    printf '%s=%q\n' "${key}" "${val}" >> "${ENV_FILE}"
}

write_env RISINGWAVE_HOST "${RISINGWAVE_HOST:-risingwave}"
write_env RISINGWAVE_PORT "${RISINGWAVE_PORT:-4566}"
write_env RISINGWAVE_DB "${RISINGWAVE_DB:-dev}"
write_env RISINGWAVE_USER "${RISINGWAVE_USER:-root}"
write_env COMPACT_TARGET_FILE_SIZE_MB "${COMPACT_TARGET_FILE_SIZE_MB:-128}"
write_env RETENTION_DAYS "${RETENTION_DAYS:-7}"
write_env LAKEKEEPER_URI "${LAKEKEEPER_URI:-http://lakekeeper:8181/catalog}"
write_env LAKEKEEPER_WAREHOUSE "${LAKEKEEPER_WAREHOUSE:-lakehouse}"
write_env S3_REGION "${S3_REGION:-us-east-1}"
write_env LANCEDB_BUCKET "${LANCEDB_BUCKET:-lancedb}"
write_env LANCEDB_RETENTION_DAYS "${LANCEDB_RETENTION_DAYS:-7}"

# Optional/cloud-sensitive vars: only persist when explicitly provided (preserves IAM roles & native S3)
for opt_var in S3_ENDPOINT S3_PATH_STYLE_ACCESS AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN LANCEDB_URI LANCEDB_ALLOW_HTTP S3_BUCKET; do
    if [ -n "${!opt_var:-}" ]; then
        write_env "${opt_var}" "${!opt_var}"
    fi
done

CRON_SCHEDULE="${COMPACT_CRON:-0 * * * *}"
if [[ ! "${CRON_SCHEDULE}" =~ ^[0-9*,/-]+\ [0-9*,/-]+\ [0-9*,/-]+\ [0-9*,/-]+\ [0-9*,/-]+$ ]]; then
    echo "Error: Invalid COMPACT_CRON expression '${CRON_SCHEDULE}'" >&2
    exit 1
fi
printf '%s /scripts/run_compaction.sh\n' "${CRON_SCHEDULE}" > "${CRONTAB_FILE}"
chmod 0600 "${CRONTAB_FILE}"

echo "Starting non-root RisingWave + Lakekeeper + LanceDB Compactor Daemon (supercronic)..."
exec /usr/local/bin/supercronic "${CRONTAB_FILE}"
