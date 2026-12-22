FROM python:3.12.9-slim-bookworm

ARG TARGETARCH=amd64
ARG SUPERCRONIC_VERSION=v0.2.33

# Install psql client, curl, bash, ca-certificates, and tzdata (no root cron daemon)
RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
    ca-certificates \
    curl \
    postgresql-client \
    tzdata \
    && rm -rf /var/lib/apt/lists/*

# Install pinned supercronic with SHA-256 verification for non-root scheduled compaction
RUN set -euo pipefail; \
    case "${TARGETARCH}" in \
        amd64) \
            SC_URL="https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-amd64"; \
            SC_SHA="fe9525224be5a4d2c7a49711e33159b321662988d68122f593261b120c7f571d" \
            ;; \
        arm64) \
            SC_URL="https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-arm64"; \
            SC_SHA="c2f0c3c4427b963d7f46166a5e1b86d60c534789c2e867c5c8133d137d106684" \
            ;; \
        *) echo "Unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "${SC_URL}" -o /usr/local/bin/supercronic; \
    echo "${SC_SHA}  /usr/local/bin/supercronic" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/supercronic

# Install exact pinned Python dependencies
COPY docker/compactor/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt && rm -f /tmp/requirements.txt

# Create non-root user (UID 10001) and app directory
RUN useradd --create-home --uid 10001 --shell /bin/bash compactor \
    && mkdir -p /app \
    && chown -R compactor:compactor /app /home/compactor

WORKDIR /app

# Entrypoint safely persists shell-escaped Docker env vars (mode 0600) for supercronic
RUN cat <<'EOF' > /entrypoint.sh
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
EOF
RUN chmod 0755 /entrypoint.sh

USER compactor

# Pre-install DuckDB extensions in the non-root user's home directory
RUN python3 -c "import duckdb; c = duckdb.connect(); c.execute('INSTALL httpfs; INSTALL iceberg;')"

ENTRYPOINT ["/entrypoint.sh"]
