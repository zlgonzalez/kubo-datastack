# Quickstart Guide: Generic Postgres CDC to Iceberg Data Stack with RisingWave

**Branch**: `001-postgres-iceberg-cdc`  
**Date**: 2026-10-02  
**Feature Spec**: [spec.md](./spec.md)

---

## 1. Prerequisites

- **Docker & Docker Compose** (v2.20+)
- **GNU Make** (v4.0+)
- **Python 3.8+** (for pipeline manager CLI)
- Minimum system resources: 2 CPU cores, 4 GB RAM.

---

## 2. Quickstart: Start the Data Stack

Bring up PostgreSQL, MinIO, Lakekeeper REST catalog, RisingWave, and the scheduled compactor:
```bash
make up
```

Initialize base PostgreSQL publication infrastructure:
```bash
make init
```

---

## 3. How External Applications Use the Stack

Any application using PostgreSQL can define its own tables and automatically stream them to Iceberg on S3 with **zero hardcoded SQL scripts**.

### Method A: Register an Individual Table
1. Your application creates its table in PostgreSQL:
   ```sql
   CREATE TABLE public.products (
       product_id   VARCHAR(36) PRIMARY KEY,
       name         VARCHAR(255) NOT NULL,
       price        NUMERIC(10, 2) NOT NULL,
       created_at   TIMESTAMPTZ DEFAULT NOW()
   );
   ```

2. Register the table with the pipeline manager:
   ```bash
   make register-table TABLE=products
   ```
   *The pipeline manager introspects `products`, enables logical replication, registers the RisingWave CDC source table, and creates the Iceberg sink in Lakekeeper.*

### Method B: Auto-Discover & Synchronize All Tables
If your application has already applied several migrations:
```bash
make sync-all
```
*Discovers all PostgreSQL tables with primary keys and registers any missing tables automatically.*

### Method C: Inspect Registered Pipelines
```bash
make list-tables
```

---

## 4. Running the E-Commerce Test Fixture & Verification

To verify the stack end-to-end, an e-commerce test workload is provided under `examples/ecommerce/`:

```bash
# 1. Apply test schema and seed initial records
make seed-example

# 2. Synchronize all example tables to RisingWave & Iceberg
make sync-all

# 3. Check health and replication status
make status

# 4. Run automated row-level reconciliation test
make test

# 5. Trigger on-demand table compaction
make compact
```

---

## 5. Cloud Deployment (Native S3)

When deploying to public cloud (AWS, GCP, Cloudflare R2), MinIO is omitted in favor of native cloud object storage.

```bash
cp .env.cloud.example .env
# Edit .env with your cloud S3 credentials & bucket
make up-cloud
make init
make sync-all
```

---

## 6. MicroVM Deployment Notes (Fly.io / Firecracker)

- Resource budget: configured memory limits total **~2.1 GB RAM**.
- Run with `docker compose -f docker-compose.cloud.yml up -d`.
- Attach persistent volume at `/var/lib/postgresql/data` for source OLTP WAL persistence.
