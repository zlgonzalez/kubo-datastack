#!/usr/bin/env bash
set -e

S3_BUCKET="${S3_BUCKET:-warehouse}"
AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-minioadmin}"
AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-minioadmin}"
S3_REGION="${S3_REGION:-us-east-1}"

echo "Waiting for MinIO endpoint at http://minio:9000..."
until curl -sf http://minio:9000/minio/health/live >/dev/null 2>&1; do
    echo "Waiting for MinIO to report live..."
    sleep 1
done

echo "MinIO is live. Initializing bucket 's3://${S3_BUCKET}'..."
export AWS_ACCESS_KEY_ID
export AWS_SECRET_ACCESS_KEY
export AWS_DEFAULT_REGION="${S3_REGION}"

aws --endpoint-url="http://minio:9000" s3 mb "s3://${S3_BUCKET}" || echo "Bucket already exists."
echo "MinIO initialization completed successfully."
exit 0
