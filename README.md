# Generic Data Stack: PostgreSQL CDC to Apache Iceberg on S3 with Scheduled Compaction

A high-performance, lightweight, and cloud-portable data platform that streams transactional change data capture (CDC) from **arbitrary PostgreSQL application tables** into Apache Iceberg tables stored on S3-compatible object storage via open-source RisingWave, cataloged by Lakekeeper, and maintained with scheduled compaction.

Designed to run locally with MinIO or in production on public cloud object storage and microVMs (such as Fly.io or Firecracker) with a minimal resource footprint (≤ 2.5 GB RAM).

---

## Architecture Overview

```
                      +---------------------------------------+
                      |       PostgreSQL OLTP Database        |
                      |  (wal_level=logical, pg_cdc_pub)      |
                      +-------------------+-------------------+
                                          |
                                          | Logical Decoding (WAL)
                                          v
                      +---------------------------------------+
                      |         RisingWave Engine             |
                      |   - Dynamic PostgreSQL CDC Sources    |
                      |   - Micro-batch Streaming Engine      |
                      |   - Apache Iceberg Upsert Sinks       |
                      |   - Iceberg Compactor Coordinator     |
                      +---------+-------------------+---------+
                                |                   |
             Iceberg REST API   |                   | Direct Parquet Commits
                                v                   v
                      +-------------------+   +-----------------------+
                      | Lakekeeper        |   | Object Storage        |
                      | Iceberg REST      |   | - MinIO (Local Dev)   |
                      | Catalog (Rust)    |   | - AWS S3 / R2 (Cloud) |
                      +-------------------+   +-----------------------+
                                ^
                                | Dynamic Compaction SQL
                      +---------+-------------------+
                      |   Compactor Daemon (Cron)   |
                      | Lightweight Alpine Runner   |
                      +-----------------------------+
```

### Key Highlights
- **Generic & Application-Agnostic**: Any application connecting to PostgreSQL can dynamically register tables into the CDC -> Iceberg pipeline without hardcoded SQL scripts.
- **Automated Schema Introspection**: The pipeline manager (`scripts/manage_pipeline.py`) inspects PostgreSQL catalogs (`information_schema`, `pg_catalog`), sets `REPLICA IDENTITY FULL`, maps data types, and provisions RisingWave CDC sources and Iceberg sinks on the fly.
- **Brokerless CDC**: Direct connection between RisingWave and PostgreSQL logical replication slots—no Kafka, Zookeeper, or Debezium clusters.
- **Lakekeeper REST Catalog**: Rust-based Iceberg REST Catalog (<50 MB RAM, boots in milliseconds), replacing heavy JVM catalogs.
- **In-Engine Compaction**: Consolidates small micro-batch streaming files into target-sized Parquet files via RisingWave SQL without external Spark/Flink engines.
- **Modular Storage**: Local development runs with MinIO; cloud deployment artifact (`docker-compose.cloud.yml`) bypasses MinIO to write directly to native cloud object storage.
- **MicroVM Ready**: Tuned for 2 to 4 GB RAM microVMs (Fly.io, AWS Firecracker).

---

## Quickstart: Start the Data Stack

### 1. Prerequisites
- Docker & Docker Compose (v2.20+)
- GNU Make (v4.0+)
- Python 3.8+
- curl & jq

### 2. Launch Local Stack (with MinIO)
```bash
# Start Postgres, MinIO, Lakekeeper, RisingWave, and Compactor
make up

# Initialize base CDC publication infrastructure
make init
```

---

## How External Applications Use This Stack

Any application using PostgreSQL can define tables using its own migrations (Flyway, Alembic, Prisma, raw DDL) and seamlessly stream them into Apache Iceberg.

### 1. Register a Specific Table
Once your application creates a table in PostgreSQL (e.g., `products`):
```bash
make register-table TABLE=products
```
*Introspects columns and primary keys, enables replica identity, adds to publication, and creates the RisingWave CDC source table and Iceberg sink.*

### 2. Auto-Synchronize All Candidate Tables
If your application has multiple tables:
```bash
make sync-all
```
*Discovers all tables with primary keys and registers any missing ones into the pipeline.*

### 3. Check Pipeline Status
```bash
make list-tables
```

---

## Running the E-Commerce Test Fixture

A sample e-commerce workload is included under `examples/ecommerce/` to verify the pipeline:

```bash
# 1. Apply test schema (customers, orders, order_items) & seed mutations
make seed-example

# 2. Check health and replication status
make status

# 3. Run automated multi-table reconciliation test
make test

# 4. Trigger on-demand compaction across all active Iceberg sinks
make compact

# 5. Tear down
make down
```

---

## Cloud Deployment (Native S3)

When deploying to AWS, GCP, or Cloudflare, omit MinIO and connect directly to your cloud object store.

### 1. Configure Cloud Credentials
Create `.env` from template:
```bash
cp .env.cloud.example .env
```
Edit `.env`:
```ini
POSTGRES_USER=app_user
POSTGRES_PASSWORD=your_secure_password
POSTGRES_DB=production_oltp

# Cloud Object Storage
S3_ENDPOINT=                       # Leave empty for AWS S3
S3_BUCKET=my-cloud-lakehouse-bucket
S3_REGION=us-east-1
AWS_ACCESS_KEY_ID=AKIA...
AWS_SECRET_ACCESS_KEY=...
S3_PATH_STYLE_ACCESS=false

# Lakekeeper Catalog
LAKEKEEPER_PORT=8181
LAKEKEEPER_WAREHOUSE=s3://my-cloud-lakehouse-bucket/warehouse

# Compaction Schedule
COMPACT_CRON=0 */2 * * *
COMPACT_TARGET_FILE_SIZE_MB=256
```

### 2. Launch Cloud Stack
```bash
make up-cloud
make init
make sync-all
```

---

## Deploying on MicroVMs (Fly.io / Firecracker)

The entire stack is configured with container memory reservations and limits totaling **~2.1 GB RAM** in cloud mode:

| Service | Memory Limit | Purpose |
|---|---|---|
| `postgres` | 384 MB | Source OLTP with `wal_level=logical` and `shared_buffers=128MB` |
| `lakekeeper` | 128 MB | Rust Iceberg REST Catalog |
| `risingwave` | 1536 MB | Streaming ingestion engine and Iceberg compactor |
| `compactor` | 64 MB | Alpine cron runner issuing compaction SQL |

---

## Makefile Reference

| Target | Description |
|---|---|
| `make up` | Start local data stack with MinIO emulation |
| `make down` | Stop local data stack |
| `make up-cloud` | Start cloud data stack (omits MinIO, connects to native S3) |
| `make down-cloud`| Stop cloud data stack |
| `make init` | Initialize PostgreSQL CDC base publication infrastructure |
| `make register-table TABLE=<name>` | Dynamically register an arbitrary table into CDC & Iceberg |
| `make sync-all` | Auto-discover and register all candidate tables in PostgreSQL |
| `make list-tables` | View registered tables and replication matrix |
| `make drop-table TABLE=<name>` | Deregister a table from CDC & Iceberg sinks |
| `make seed-example`| Apply e-commerce test schema and seed transactional mutations |
| `make compact` | Trigger Iceberg compaction across all active sinks |
| `make status` | Inspect replication slots, table health, and catalog status |
| `make test` | Run automated multi-table reconciliation test (depends on `init` and `seed-example`) |
| `make logs` | Tail logs across all stack containers |
| `make clean` | Stop all containers and wipe local volumes |
| `make up-prod` | Start Day-1 minimal production profile (≤512 MB PostgreSQL, TLS, internal network) |
| `make down-prod` | Stop Day-1 production profile |
| `make prod-backup` | Run one-shot encrypted PostgreSQL backup to Cloudflare R2 (`kubo-backups`) |
| `make prod-verify-restore` | Download, decrypt, and verify restore of the latest R2 backup |
| `make prod-lancedb-compact` | Run one-shot daily LanceDB compaction on Cloudflare R2 (`kubo-lancedb`) |
| `make prod-sync-roles` | Idempotently sync or rotate Day-1 least-privilege PostgreSQL roles |
| `make test-prod` | Run Day-1 production profile integration verification |
| `make lint-security` | Run static security invariants and Python unit/contract tests |

---

## Day-1 Cost-Optimized Production Profile (4 GB VPS — Option B)

For Day-1 launch on a single 4 GB shared VPS, `docker-compose.prod.yml` runs **only** PostgreSQL 16 + Apache AGE (capped at `512M` RAM) and defers RisingWave, Lakekeeper, and Iceberg analytics to Phase 2:

- **Network & TLS**: Zero host `0.0.0.0` port bindings; PostgreSQL joins `kubo_internal` exclusively and enforces TLS (`hostssl` + `scram-sha-256`, rejecting `hostnossl`).
- **WAL Disk Hygiene**: Uses `config/postgres/postgresql.prod.conf` with `wal_level = replica` and `max_replication_slots = 0` (no logical WAL bloat or `REPLICA IDENTITY FULL`).
- **Least-Privilege Roles**: `docker/postgres/init-prod-roles.sh` and `docker/postgres/init-context-engine.sh` provision non-superuser `migrator`, `api_app` (`elderly-microservices`), `agents_app` (`kubo-agents`), `context_engine_rw`, and `context_engine_ro` from mandatory environment secrets.
- **Encrypted Nightly Backups (`kubo-backups`)**: `scripts/backup_postgres.sh` streams `pg_dump -Fc` directly into `age` (asymmetric public key — VPS never holds the decryption key) or `gpg`, uploads to Cloudflare R2 with `.sha256` checksums, and prunes backups older than 14 days. Verify restores anytime via `make prod-verify-restore` or `.github/workflows/verify-restore.yml`.
- **Daily One-Shot LanceDB Compaction (`kubo-lancedb`)**: Runs via `make prod-lancedb-compact` (host cron/systemd timer) or `.github/workflows/lancedb-compaction.yml` with `LANCEDB_ALLOW_HTTP=false`, keeping **0 MB** of idle compactor RAM on the VPS.

### Phase-2 Deferred Analytics Prerequisites

Before activating `docker-compose.cloud.yml` on a dedicated analytics host in Phase 2:
1. Supply all required secrets (`LAKEKEEPER_ENCRYPTION_KEY`, DB/Context Engine role passwords, S3/R2 credentials) — Compose fails fast if any are missing.
2. Configure an explicit non-PHI table allowlist in `config/cdc_allowlist.txt` or `CDC_TABLE_ALLOWLIST` (`--schema all` is disabled by default and blocked in `prod`/`cloud`).
3. Ports `5432`, `8181`, `4566`, and `5691` bind to `127.0.0.1` only. Before exposing Lakekeeper or RisingWave beyond loopback/SSH tunnel, enable **Lakekeeper OIDC** (`LAKEKEEPER__OPENID_PROVIDER_URI`, `LAKEKEEPER__OPENID_AUDIENCE`) and **RisingWave authentication + TLS**.

---

## Continuous Integration (GitHub Actions)

An automated end-to-end CI pipeline is provided in [`.github/workflows/test.yml`](.github/workflows/test.yml), alongside security, lint, compose-validation, and unit-test gates in [`.github/workflows/security-lint.yml`](.github/workflows/security-lint.yml).

On every push or pull request, the workflow:
1. Provisions an `ubuntu-latest` runner with Python 3.12 and Docker.
2. Spins up the data stack via `make up`.
3. Waits for container readiness (PostgreSQL healthcheck, Lakekeeper catalog HTTP API, RisingWave query port).
4. Executes the full reconciliation test suite via `make test` (initializes publication, applies schema, seeds transactional mutations, and reconciles row counts).
5. Tests automated Iceberg compaction and snapshot expiration via `make compact`.
6. Inspects pipeline observability via `make status`.
7. Dumps container diagnostics and logs if any step fails.
8. Tears down containers cleanly via `make down`.
