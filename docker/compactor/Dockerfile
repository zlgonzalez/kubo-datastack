FROM python:3.12-slim

# Install psql client, cron, curl, and bash
RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
    cron \
    curl \
    postgresql-client \
    tzdata \
    && rm -rf /var/lib/apt/lists/*

# Install PyIceberg + DuckDB for full Iceberg compaction & delete-file cleanup
RUN pip install --no-cache-dir pyiceberg pyarrow duckdb && \
    python3 -c "import duckdb; c = duckdb.connect(); c.execute('INSTALL httpfs; INSTALL iceberg;')"

WORKDIR /app

# Copy default crontab
COPY docker/compactor/crontab /etc/cron.d/compactor
RUN chmod 0644 /etc/cron.d/compactor

# Entrypoint persists Docker env vars for cron and supports overriding $COMPACT_CRON
RUN cat <<'EOF' > /entrypoint.sh
#!/usr/bin/env bash
set -e

cat <<ENVEOF > /etc/compactor.env
RISINGWAVE_HOST=${RISINGWAVE_HOST:-risingwave}
RISINGWAVE_PORT=${RISINGWAVE_PORT:-4566}
RISINGWAVE_DB=${RISINGWAVE_DB:-dev}
RISINGWAVE_USER=${RISINGWAVE_USER:-root}
COMPACT_TARGET_FILE_SIZE_MB=${COMPACT_TARGET_FILE_SIZE_MB:-128}
LAKEKEEPER_URI=${LAKEKEEPER_URI:-http://lakekeeper:8181/catalog}
LAKEKEEPER_WAREHOUSE=${LAKEKEEPER_WAREHOUSE:-lakehouse}
S3_ENDPOINT=${S3_ENDPOINT:-http://minio:9000}
S3_REGION=${S3_REGION:-us-east-1}
S3_PATH_STYLE_ACCESS=${S3_PATH_STYLE_ACCESS:-true}
AWS_ACCESS_KEY_ID=${AWS_ACCESS_KEY_ID:-minioadmin}
AWS_SECRET_ACCESS_KEY=${AWS_SECRET_ACCESS_KEY:-minioadmin}
ENVEOF

if [ -n "$COMPACT_CRON" ]; then
  echo "$COMPACT_CRON root /scripts/run_compaction.sh >> /var/log/compactor.log 2>&1" > /etc/cron.d/compactor
else
  echo "0 * * * * root /scripts/run_compaction.sh >> /var/log/compactor.log 2>&1" > /etc/cron.d/compactor
fi
chmod 0644 /etc/cron.d/compactor
touch /var/log/compactor.log
echo "Starting RisingWave + Lakekeeper Iceberg Compactor Daemon..."
cron
exec tail -f /var/log/compactor.log
EOF
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
