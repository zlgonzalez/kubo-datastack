#!/usr/bin/env bash
set -euo pipefail

S3_BUCKET="${S3_BUCKET:-warehouse}"
LANCEDB_BUCKET="${LANCEDB_BUCKET:-lancedb}"
AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-minioadmin}"
AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-minioadmin}"
S3_REGION="${S3_REGION:-us-east-1}"
MAX_RETRIES="${MINIO_INIT_MAX_RETRIES:-60}"

if [ "${S3_BUCKET}" = "${LANCEDB_BUCKET}" ]; then
    echo "Error: LANCEDB_BUCKET ('${LANCEDB_BUCKET}') must be isolated from S3_BUCKET ('${S3_BUCKET}')." >&2
    exit 1
fi

echo "Waiting for MinIO endpoint at http://minio:9000..."
attempt=0
until curl -sf http://minio:9000/minio/health/live >/dev/null 2>&1; do
    attempt=$((attempt + 1))
    if [ "${attempt}" -ge "${MAX_RETRIES}" ]; then
        echo "Error: MinIO did not become live after ${MAX_RETRIES} attempts." >&2
        exit 1
    fi
    echo "Waiting for MinIO to report live (${attempt}/${MAX_RETRIES})..."
    sleep 1
done

export AWS_ACCESS_KEY_ID
export AWS_SECRET_ACCESS_KEY
export AWS_DEFAULT_REGION="${S3_REGION}"

ensure_bucket() {
    local bucket="$1"
    if aws --endpoint-url="http://minio:9000" s3api head-bucket --bucket "${bucket}" >/dev/null 2>&1; then
        echo "Bucket 's3://${bucket}' already exists."
    else
        echo "Creating bucket 's3://${bucket}'..."
        aws --endpoint-url="http://minio:9000" s3 mb "s3://${bucket}"
    fi
}

echo "MinIO is live. Initializing buckets 's3://${S3_BUCKET}' and 's3://${LANCEDB_BUCKET}'..."
ensure_bucket "${S3_BUCKET}"
ensure_bucket "${LANCEDB_BUCKET}"
echo "MinIO initialization completed successfully."
exit 0
