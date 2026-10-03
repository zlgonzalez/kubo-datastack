# Contract: Docker Compose Architecture & Service Specification

**Branch**: `001-postgres-iceberg-cdc`  
**Date**: 2026-10-02  
**Feature Spec**: [spec.md](../spec.md)

---

## 1. Services Overview

| Service | Image | Local Port | Role | MicroVM RAM Target |
|---|---|---|---|---|
| `postgres` | `postgres:16-alpine` | `5432` | Source OLTP DB with logical replication enabled | ~150 MB |
| `minio` | `minio/minio:RELEASE.2024-05-10T01-41-38Z` | `9000` (API), `9001` (Console) | S3-compatible object storage (local profile only) | ~100 MB |
| `minio-init` | `minio/mc:RELEASE.2024-05-09T17-04-24Z` | None (one-shot) | Creates `warehouse` bucket & sets public/readwrite policies | <20 MB |
| `lakekeeper` | `ghcr.io/lakekeeper/lakekeeper:latest` | `8181` | Apache Iceberg REST Catalog | ~50 MB |
| `risingwave` | `risingwavelabs/risingwave:v2.1.0` | `4566` (SQL), `5691` (Dashboard) | Streaming engine: CDC reader, Iceberg sink, and compactor | ~1.5 GB |
| `compactor` | `alpine:3.20` | None (background runner) | Cron runner issuing periodic Iceberg compaction SQL to RisingWave | <20 MB |

---

## 2. Environment Variables & Secret Contract

| Variable Name | Default (Local) | Cloud Example (AWS S3) | Description |
|---|---|---|---|
| `POSTGRES_USER` | `postgres` | `app_user` | PostgreSQL user |
| `POSTGRES_PASSWORD` | `postgres` | `${SECRET_PG_PASS}` | PostgreSQL password |
| `POSTGRES_DB` | `oltp` | `production_oltp` | Source database name |
| `S3_ENDPOINT` | `http://minio:9000` | Empty or `https://s3.us-east-1.amazonaws.com` | S3 endpoint URL (empty uses standard AWS endpoints) |
| `S3_BUCKET` | `warehouse` | `my-corp-lakehouse-prod` | S3 bucket name for Iceberg table storage |
| `S3_REGION` | `us-east-1` | `us-east-1` | S3 region |
| `AWS_ACCESS_KEY_ID` | `minioadmin` | `${AWS_ACCESS_KEY_ID}` | Object storage access key |
| `AWS_SECRET_ACCESS_KEY`| `minioadmin` | `${AWS_SECRET_ACCESS_KEY}` | Object storage secret key |
| `S3_PATH_STYLE_ACCESS` | `true` | `false` | Path-style access for MinIO; false for AWS S3 virtual-hosted |
| `LAKEKEEPER_PORT` | `8181` | `8181` | Lakekeeper catalog port |
| `COMPACT_CRON` | `0 * * * *` | `0 */2 * * *` | Cron schedule for compaction (default: hourly) |
| `COMPACT_TARGET_FILE_SIZE_MB` | `128` | `256` | Target file size for compaction in MB |

---

## 3. Profiles: Local vs Cloud

### Local Profile (`docker-compose.yml`)
- Includes `minio` and `minio-init`.
- Connects Lakekeeper and RisingWave to `http://minio:9000` using path-style access.
- Automatically creates bucket `s3://warehouse/` upon launch.

### Cloud Profile (`docker-compose.cloud.yml`)
- Omits `minio` and `minio-init`.
- Lakekeeper and RisingWave connect directly to the designated cloud object storage bucket via IAM roles or environment credentials.
- Zero local disk consumption for object storage.

---

## 4. Healthcheck Contract

- **`postgres`**: `pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}`
- **`minio`** (local): `curl -f http://localhost:9000/minio/health/live || exit 1`
- **`lakekeeper`**: `curl -f http://localhost:8181/health || exit 1`
- **`risingwave`**: `psql -h localhost -p 4566 -U root -d dev -c "SELECT 1;" || exit 1`
