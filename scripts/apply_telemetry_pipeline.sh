#!/usr/bin/env bash
# ==============================================================================
# scripts/apply_telemetry_pipeline.sh: Parameterized RisingWave Telemetry Runner
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${ENV_FILE:-${ROOT_DIR}/.env}"

if [ -f "${ENV_FILE}" ]; then
    set -a
    # shellcheck disable=SC1090
    source "${ENV_FILE}"
    set +a
fi

: "${POSTGRES_USER:?POSTGRES_USER is required}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}"
: "${POSTGRES_DB:?POSTGRES_DB is required}"
: "${AWS_ACCESS_KEY_ID:?AWS_ACCESS_KEY_ID is required}"
: "${AWS_SECRET_ACCESS_KEY:?AWS_SECRET_ACCESS_KEY is required}"

PG_HOST="${POSTGRES_CDC_HOST:-postgres}"
PG_PORT="${POSTGRES_CDC_PORT:-5432}"
LAKEKEEPER_URI="${LAKEKEEPER_URI:-http://lakekeeper:8181/catalog}"
LAKEKEEPER_WAREHOUSE="${LAKEKEEPER_WAREHOUSE:-lakehouse}"
S3_ENDPOINT="${S3_ENDPOINT:-http://minio:9000}"
S3_REGION="${S3_REGION:-us-east-1}"
S3_PATH_STYLE_ACCESS="${S3_PATH_STYLE_ACCESS:-true}"
RW_HOST="${RISINGWAVE_INTERNAL_HOST:-risingwave}"
RW_PORT="${RISINGWAVE_INTERNAL_PORT:-4566}"
RW_USER="${RISINGWAVE_USER:-root}"
RW_DB="${RISINGWAVE_DB:-dev}"
COMPOSE_ARGS=()
if [ -n "${COMPOSE_FILE:-}" ]; then
    COMPOSE_ARGS+=(-f "${COMPOSE_FILE}")
fi

docker compose "${COMPOSE_ARGS[@]}" exec -T postgres psql \
    -v ON_ERROR_STOP=1 \
    -h "${RW_HOST}" \
    -p "${RW_PORT}" \
    -U "${RW_USER}" \
    -d "${RW_DB}" \
    -v pg_host="${PG_HOST}" \
    -v pg_port="${PG_PORT}" \
    -v pg_user="${POSTGRES_USER}" \
    -v pg_password="${POSTGRES_PASSWORD}" \
    -v pg_db="${POSTGRES_DB}" \
    -v lakekeeper_uri="${LAKEKEEPER_URI}" \
    -v lakekeeper_warehouse="${LAKEKEEPER_WAREHOUSE}" \
    -v s3_endpoint="${S3_ENDPOINT}" \
    -v aws_access_key_id="${AWS_ACCESS_KEY_ID}" \
    -v aws_secret_access_key="${AWS_SECRET_ACCESS_KEY}" \
    -v s3_region="${S3_REGION}" \
    -v s3_path_style_access="${S3_PATH_STYLE_ACCESS}" \
    < "${ROOT_DIR}/sql/01_telemetry_streaming_pipeline.sql"
