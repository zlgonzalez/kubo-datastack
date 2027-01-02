# Product Baseline Specification: kubo-datastack

**Status**: Canonical Behavioral Baseline (Living Document)  
**Scope**: Shipped behavior of `kubo-datastack`: the Day-1 cost-optimized hardened PostgreSQL 16 + Apache AGE production profile (with encrypted Cloudflare R2 backups and scheduled one-shot LanceDB compaction), managed LanceDB vector/multimodal store, and the local / Phase-2 hardened PostgreSQL CDC → RisingWave → Apache Iceberg (Lakekeeper) analytics stack.  
**Companion Architecture Map**: See `.specify/memory/blueprint.md` for subsystem ownership, file locations, and dependency edges.

---

## Actors & Roles

- **Platform Operator**: Provisions, starts, stops, cleans, monitors, and compacts the data stack in local or cloud environments.
- **Application Engineer**: Registers, lists, synchronizes, or deregisters PostgreSQL application tables in the CDC-to-Iceberg pipeline and runs verification workloads.
- **Analytics Consumer**: Queries real-time materialized views in RisingWave, previews tables in the Lakekeeper UI, or runs analytical queries against compacted Apache Iceberg tables in S3-compatible storage.

---

## Domain 1: Stack Provisioning & Deployment Modes

### Functional Requirements

- **FR-001 (Local Stack Provisioning)**: The system MUST support a local deployment mode that provisions PostgreSQL (with logical WAL replication enabled), MinIO S3-compatible object storage, an idempotent object-storage bucket initializer, Lakekeeper catalog database migration and REST catalog service, RisingWave standalone streaming engine, a dedicated RisingWave Iceberg compactor node, and a scheduled compaction daemon.
- **FR-002 (Cloud Stack Provisioning)**: The system MUST support a Phase-2 cloud analytics deployment mode that omits local MinIO emulation and connects Lakekeeper, RisingWave, and the compactor directly to an external S3-compatible object store using explicitly configured credentials, region, endpoint, and path-style access settings, while enforcing fail-fast secret validation (FR-055, FR-056) and loopback/private-only port bindings (FR-057).
- **FR-003 (Environment Bootstrapping)**: When starting the local stack without a local environment configuration file, the system MUST initialize one from the local example defaults before launching services.
- **FR-004 (Catalog Database & Bucket Readiness)**: On initial startup, PostgreSQL MUST provision a dedicated `lakekeeper` database for catalog metadata, and in local mode the bucket initializer MUST wait until object storage reports live before idempotently creating the configured warehouse bucket.
- **FR-005 (MicroVM Resource & CDC Readiness)**: PostgreSQL MUST start configured for logical replication (`wal_level = logical`, up to 10 WAL senders and 10 replication slots) within MicroVM-appropriate memory bounds, and RisingWave MUST run with periodic streaming checkpoints (10s default, 1s minimum) and barrier reads enabled for batch queries.
- **FR-006 (Teardown & Volume Cleanup)**: Operators MUST be able to stop services non-destructively (preserving volumes) or perform a full clean teardown that stops containers and removes local data volumes and orphaned services.

### Acceptance Scenarios

- **Scenario 1.1 — Local Startup with Fresh Environment**
  - **Given** no local `.env` configuration exists and no containers are running,
  - **When** the Platform Operator starts the local stack,
  - **Then** default local environment settings are created, all local services start with resource limits, the `lakekeeper` database and S3 warehouse bucket are provisioned idempotently, and the Lakekeeper warehouse bootstrap is triggered.
- **Scenario 1.2 — Cloud Startup**
  - **Given** cloud S3 credentials and PostgreSQL credentials are configured,
  - **When** the Platform Operator starts the cloud stack,
  - **Then** PostgreSQL, Lakekeeper, RisingWave, and the compactors start without provisioning a local MinIO service.

---

## Domain 2: Iceberg Catalog & Warehouse Bootstrapping

### Functional Requirements

- **FR-007 (Idempotent Lakekeeper Bootstrap)**: Before registering tables or upon local stack startup, the system MUST idempotently bootstrap the Lakekeeper catalog service (accepting terms of use) and ensure the configured warehouse exists.
- **FR-008 (Warehouse Readiness Polling)**: When invoked as a standalone warehouse-ensure operation during stack startup, the system MUST poll the Lakekeeper health endpoint for up to 60 seconds (at 2-second intervals) before attempting bootstrap, and MUST exit gracefully with a notice if Lakekeeper remains unreachable.
- **FR-009 (Browser-Reachable Storage Profile Reconciliation)**: When configuring or reconciling a Lakekeeper S3 warehouse profile, the system MUST store the configured browser-reachable S3 endpoint (`LAKEKEEPER_S3_ENDPOINT`, falling back to `S3_ENDPOINT`). When targeting MinIO, the system MUST enable STS-vended credentials (`sts-enabled = true`) and set storage flavor to `minio` so in-browser Lakekeeper UI previews (DuckDB-WASM) can read Iceberg metadata and data files without CORS or remote-signing failures; otherwise it MUST use the `aws` flavor.
- **FR-010 (MinIO CORS Support)**: In local mode, MinIO MUST expose CORS headers (`MINIO_API_CORS_ALLOW_ORIGIN`, defaulting to `*`) and a network alias matching the browser-reachable S3 host (`minio.localhost` by default) so both containers and host browsers resolve the same endpoint URL.

### Acceptance Scenarios

- **Scenario 2.1 — Reconciling an Existing MinIO Warehouse**
  - **Given** a Lakekeeper warehouse already exists with a container-only endpoint or `sts-enabled = false`,
  - **When** warehouse bootstrap runs against a MinIO target,
  - **Then** the warehouse storage profile is updated via the management API to the browser-reachable endpoint with `sts-enabled = true` and `flavor = "minio"`.

---

## Domain 3: Dynamic CDC Pipeline Management

### Functional Requirements

- **FR-011 (CDC Publication Bootstrap)**: Pipeline initialization MUST idempotently create the PostgreSQL logical publication `pg_cdc_publication` and then synchronize only tables permitted by the configured non-PHI CDC allowlist (FR-058) rather than blindly ingesting all user schemas.
- **FR-012 (Shared CDC Source)**: Before creating any per-table CDC ingestion table, the system MUST idempotently create a shared RisingWave `postgres-cdc` source (`pg_cdc_source`) bound to logical replication slot `rw_cdc_slot` and publication `pg_cdc_publication`.
- **FR-013 (Schema Introspection & Primary Key Requirement)**: Registering a table MUST introspect its columns, PostgreSQL data types, and primary key constraints from `information_schema`. Registration MUST fail with an error if the table does not exist or has no `PRIMARY KEY` defined.
- **FR-014 (PostgreSQL-to-RisingWave Type Mapping)**: The system MUST map standard PostgreSQL scalar, temporal, binary, and JSON types (`varchar`/`text`/`char`/`uuid`/`citext` → `VARCHAR`, `int2`/`smallserial` → `SMALLINT`, `int4`/`serial` → `INT`, `int8`/`bigserial` → `BIGINT`, `numeric`/`decimal` → `NUMERIC`, `real`/`float4` → `REAL`, `double precision`/`float8` → `DOUBLE PRECISION`, `bool`/`boolean` → `BOOLEAN`, `date` → `DATE`, `time` → `TIME`, `timestamp` → `TIMESTAMP`, `timestamptz` → `TIMESTAMPTZ`, `json`/`jsonb` → `JSONB`, `bytea` → `BYTEA`) and MUST fall back to `VARCHAR` for any unrecognized PostgreSQL type.
- **FR-015 (Table Replication Identity & Publication Membership)**: Registering a table MUST set `REPLICA IDENTITY FULL` on the PostgreSQL table and add it to `pg_cdc_publication` (ignoring already-in-publication notices).
- **FR-016 (Deterministic Pipeline Object Naming)**: For tables in the `public` schema, created pipeline objects MUST be named `<table>_source` (RisingWave CDC table), `<table>_iceberg_sink` (RisingWave sink), and `<table>_lakehouse` (Iceberg table in namespace `lakehouse`). For tables in any non-`public` schema `<schema>`, object names MUST be prefixed with `<schema>_` (`<schema>_<table>_source`, `<schema>_<table>_iceberg_sink`, `<schema>_<table>_lakehouse`).
- **FR-017 (Upsert Iceberg Sink Provisioning)**: Registering a table MUST idempotently create an Iceberg `upsert` sink from the RisingWave CDC source table into the Lakekeeper REST catalog with `primary_key` set to the introspected primary key columns, `force_compaction = 'true'`, and `create_table_if_not_exists = 'true'`.
- **FR-018 (Background DDL & Parallelism Controls)**: Sink creation MUST execute with `SET BACKGROUND_DDL = true` by default (controllable via `RW_BACKGROUND_DDL` or a `--no-background-ddl` flag to wait synchronously for backfill), and table/sink creation MUST apply `SET streaming_parallelism = <n>` when explicitly configured via environment or CLI option.
- **FR-019 (Multi-Schema Discovery & System Exclusions)**: Listing (`list-tables`) and explicit schema-scoped discovery MUST accept a single schema name, a comma-separated list of schemas, or `all` (all non-system PostgreSQL namespaces excluding `pg_*`, `information_schema`, `rw_catalog`, and `lakekeeper`), while Phase-2 CDC synchronization MUST enforce an explicit non-PHI table allowlist instead of `--schema all` (FR-058). Within target schemas, discovery MUST exclude `pg_*`, `sql_*`, and `_sqlx_*` tables, and in `public` MUST additionally exclude Lakekeeper internal catalog tables. During batch synchronization, tables that fail registration (such as tables without primary keys) MUST be skipped with a warning rather than aborting remaining tables.
- **FR-020 (Pipeline Status Listing)**: Listing tables MUST display each discovered candidate table alongside whether it is currently a member of `pg_cdc_publication` (`YES`/`NO`) and its deterministic RisingWave source table and Iceberg sink identifiers (derived from schema/table naming conventions).
- **FR-021 (Table Deregistration)**: Deregistering a table MUST drop its RisingWave Iceberg sink (`IF EXISTS`), drop its RisingWave CDC source table (`IF EXISTS`), and remove the table from `pg_cdc_publication` (`IF EXISTS`), preserving existing Iceberg data in object storage.

### Acceptance Scenarios

- **Scenario 3.1 — Registering a Valid Application Table**
  - **Given** a PostgreSQL table `public.products` exists with a primary key,
  - **When** the Application Engineer registers `products`,
  - **Then** PostgreSQL sets `REPLICA IDENTITY FULL` and adds `public.products` to `pg_cdc_publication`, and RisingWave creates `products_source` and `products_iceberg_sink` targeting Iceberg table `lakehouse.products_lakehouse`.
- **Scenario 3.2 — Rejecting a Table Without a Primary Key**
  - **Given** a PostgreSQL table `public.audit_log` has no `PRIMARY KEY`,
  - **When** the Application Engineer attempts to register `audit_log`,
  - **Then** registration fails with a validation error stating that CDC Iceberg upsert requires a primary key.
- **Scenario 3.3 — Auto-Sync Across Schemas with Partial Failures**
  - **Given** multiple user schemas exist and one table lacks a primary key,
  - **When** the Application Engineer runs `sync-all --schema all`,
  - **Then** the invalid table is skipped with a warning and all remaining valid user tables are registered without touching PostgreSQL or Lakekeeper system tables.
- **Scenario 3.4 — Deregistering a Table**
  - **Given** `public.orders` is registered in the pipeline,
  - **When** the Application Engineer drops `orders` from the pipeline,
  - **Then** `orders_iceberg_sink` and `orders_source` are removed from RisingWave and `public.orders` is removed from `pg_cdc_publication`.

---

## Domain 4: Iceberg Compaction & Maintenance

### Functional Requirements

- **FR-022 (Two-Stage Compaction Cycle)**: Running a compaction cycle MUST execute two stages in order:
  1. **RisingWave Sink Vacuum**: Discover active Iceberg sinks (or target a specific sink/table) and run `VACUUM FULL <sink>`. If RisingWave reports that no dedicated Iceberg compactor is available, the runner MUST automatically fall back to `VACUUM <sink>` for manifest rewrite and snapshot expiration.
  2. **Catalog-Wide Lakekeeper Compaction & Delete-File Cleanup**: Inspect tables across all namespaces in the Lakekeeper warehouse (or a specified target table matching either exact name or `<name>_lakehouse`, optionally namespace-qualified) and compact any table that has more than 1 data file, any delete files, or any delete manifests.
- **FR-023 (Merge-on-Read Overwrite & Counter Cleanup)**: When compacting a Lakekeeper table, the system MUST read the current spec-correct live rows via Merge-on-Read (applying all position and equality deletes), align column types to the Iceberg table's exact schema, atomically overwrite the table into a single clean data file with zero delete files, and record `removed-delete-files`, `removed-position-deletes`, and `removed-equality-deletes` snapshot properties when non-zero stale counters exist.
- **FR-024 (Snapshot Expiration)**: After compaction (or whenever a table has more than 1 snapshot), the Lakekeeper compactor MUST calculate the expiration cutoff using `RETENTION_DAYS` (`now(UTC) - RETENTION_DAYS`), expiring historical snapshots older than the cutoff while retaining snapshots within the `RETENTION_DAYS` window and always preserving at least the current live snapshot. Invalid (negative or non-integer) `RETENTION_DAYS` values MUST be rejected with a clear error.
- **FR-025 (Container-Safe Storage Endpoint Override)**: When running compaction inside a container where Lakekeeper vends a browser-only S3 endpoint (such as `minio.localhost`), the compactor MUST override Iceberg FileIO to use the container-reachable S3 endpoint.
- **FR-026 (Dry-Run & Failure Reporting)**: The Lakekeeper compactor MUST support a `--dry-run` mode that reports tables needing maintenance without modifying snapshots, and MUST report a summary of compacted, skipped, and failed tables, exiting non-zero if any table fails or an explicitly targeted table is not found.
- **FR-027 (Scheduled Compaction Daemon)**: The compactor container MUST persist runtime connection and S3 environment variables for cron jobs and execute the compaction runner on a configurable cron schedule (`COMPACT_CRON`, defaulting to hourly `0 * * * *` in local mode and every 2 hours `0 */2 * * *` in cloud mode).
- **FR-028 (Telemetry Compaction Shortcut)**: The dedicated telemetry compaction command MUST vacuum `iceberg_telemetry_sink` and/or `telemetry_telemetry_event_staging_iceberg_sink` when present, and MUST delegate to the general compaction runner if neither telemetry sink exists.

### Acceptance Scenarios

- **Scenario 4.1 — Full Compaction with Fallback**
  - **Given** active RisingWave Iceberg sinks exist and the dedicated RisingWave Iceberg compactor node is unavailable,
  - **When** the Platform Operator triggers compaction,
  - **Then** RisingWave falls back from `VACUUM FULL` to `VACUUM` for each sink, and Lakekeeper compaction subsequently rewrites dirty tables into 1 data file with 0 delete files and expires obsolete snapshots.
- **Scenario 4.2 — Skipping Already-Clean Tables**
  - **Given** an Iceberg table has 1 data file, 0 delete files, 0 delete manifests, and 1 snapshot,
  - **When** the Lakekeeper compactor runs,
  - **Then** the table is skipped without creating a new snapshot.
- **Scenario 4.3 — Retention-Aware Iceberg Snapshot Expiration**
  - **Given** an Iceberg table has snapshots both older than and newer than `RETENTION_DAYS`,
  - **When** Iceberg snapshot expiration runs,
  - **Then** snapshots older than `now(UTC) - RETENTION_DAYS` are expired while snapshots within the `RETENTION_DAYS` window and the current live snapshot are retained, and invalid (negative or non-integer) `RETENTION_DAYS` values are rejected with a clear error.

---

## Domain 5: Telemetry Streaming & Analytics Pipeline

### Functional Requirements

- **FR-029 (Watermarked Telemetry Ingestion)**: The declarative telemetry streaming pipeline MUST ingest `telemetry.telemetry_event_staging` from `pg_cdc_source` keyed by `event_id`, with an event-time watermark `received_at - INTERVAL '1 MINUTE' WITH TTL` to enable bounded-state window closing and state eviction.
- **FR-030 (5-Minute Error Spike Aggregation)**: The pipeline MUST maintain a materialized view (`mv_error_spikes_5m`) aggregating `CRASH_AND_EXCEPTIONS` events into 5-minute tumbling windows by `(window_start, window_end, app_version, event_name)` computing `total_errors`, `distinct_traces`, and `impacted_device_models`, emitting results via `EMIT ON WINDOW CLOSE`, and indexed on `(app_version, window_start)`.
- **FR-031 (5-Minute Network Latency Percentiles)**: The pipeline MUST maintain a materialized view (`mv_network_p95_5m`) aggregating `NETWORK_TRACING` events into 5-minute tumbling windows by `(window_start, window_end, route_pattern, http_status)` computing `request_count`, `p50_duration_ms`, `p95_duration_ms`, and `p99_duration_ms`, emitting results via `EMIT ON WINDOW CLOSE`, and indexed on `(route_pattern, window_start)`.
- **FR-032 (Append-Only Telemetry Iceberg Sink)**: The pipeline MUST stream telemetry events to Iceberg table `telemetry.events` in the Lakekeeper `lakehouse` warehouse via an `append-only` sink (`force_append_only = 'true'`, `snapshot = 'false'`) to prevent replaying historical rows as duplicates if the sink is recreated against an already-populated Iceberg table.

### Acceptance Scenarios

- **Scenario 5.1 — Telemetry Streaming Window Closure**
  - **Given** `CRASH_AND_EXCEPTIONS` and `NETWORK_TRACING` events arrive in `telemetry.telemetry_event_staging` and watermarks advance past a 5-minute window boundary plus the 1-minute lag,
  - **When** an Analytics Consumer queries `mv_error_spikes_5m` and `mv_network_p95_5m`,
  - **Then** finalized per-window error counts and P50/P95/P99 latency metrics are returned.

---

## Domain 6: Observability, Example Workload & Reconciliation Verification

### Functional Requirements

- **FR-033 (Stack Health Inspection)**: The health check command MUST report (1) container status, (2) PostgreSQL logical replication slots (`slot_name`, `plugin`, `slot_type`, `active`, `wal_status`), (3) HTTP status code of the Lakekeeper `/catalog/v1/config` endpoint for the configured warehouse, (4) the multi-schema dynamic pipeline registration matrix, and (5) managed LanceDB storage reachability and table/index inventory.
- **FR-034 (Example E-Commerce Workload)**: The example workload MUST idempotently create `public.customers`, `public.orders`, and `public.order_items` (with primary keys and cascading foreign key from `order_items` to `orders`), synchronize them into RisingWave CDC and Iceberg sinks, and execute inserts (`ON CONFLICT` upserts), updates (`ord-002`, `ord-004`), and a cascading delete (`ord-009`) to exercise insert, update, and delete CDC propagation.
- **FR-035 (Multi-Table Row-Count Reconciliation)**: The reconciliation test MUST dynamically discover every table in `pg_cdc_publication`, verify its corresponding RisingWave source table exists, poll RisingWave for up to 15 seconds per table until row counts match PostgreSQL, and exit 0 only when 100% of registered tables reconcile (or when no tables are registered).
- **FR-036 (Telemetry & Partition-Pruning Verification)**: The stack MUST provide verification checks to query row counts of `mv_error_spikes_5m` and `mv_network_p95_5m` in RisingWave and to inspect `EXPLAIN` output in DuckDB for Iceberg scan partition pruning on `telemetry/events`.

### Acceptance Scenarios

- **Scenario 6.1 — End-to-End Reconciliation After Seed Workload**
  - **Given** the stack is running and initialized,
  - **When** the Application Engineer runs the example seed workload followed by the reconciliation test,
  - **Then** PostgreSQL and RisingWave report identical row counts across `public.customers` (5), `public.orders` (9 after deleting `ord-009`), and `public.order_items` (9 after cascading delete) within 15 seconds, and the test exits 0.
- **Scenario 6.2 — Missing RisingWave Source Table Detected**
  - **Given** a table is in `pg_cdc_publication` without a corresponding RisingWave source table,
  - **When** the reconciliation test runs,
  - **Then** the test reports the missing RisingWave source table and exits non-zero.

---

## Domain 7: Managed LanceDB Vector & Multimodal Store

### Functional Requirements

- **FR-037 (Isolated LanceDB Bucket Bootstrap)**: Stack initialization MUST idempotently provision and verify a dedicated managed LanceDB bucket (`LANCEDB_BUCKET`, default `lancedb`, isolated from Apache Iceberg's `S3_BUCKET` `warehouse`) across local MinIO and cloud S3 configurations, failing fast if `LANCEDB_BUCKET == S3_BUCKET` or if object storage is unreachable.
- **FR-038 (Declarative JSON Schema Table Lifecycle)**: The stack MUST provide a domain-agnostic operational CLI (`manage_lancedb.py` and `make lancedb-*` targets with automatic `compactor`-container fallback) to create/register tables from portable declarative JSON schema files (strictly validating field types, vector dimensions `1..65536`, and rejecting unknown properties with exit code `2`), list tables, inspect schemas/row counts/versions/indexes, and drop tables without hardcoding any consumer domain schemas.
- **FR-039 (Vector & BM25 Indexing)**: The operational CLI MUST support idempotent creation and refresh of full-text (BM25) and vector similarity indexes (`cosine`, `l2`, `dot`), deterministically falling back to flat scan with a warning and exit code `0` when table row count is below the IVF_PQ training threshold (`256`).
- **FR-040 (Unified Scheduled & On-Demand LanceDB Compaction)**: The compactor daemon and `run_compaction.sh` MUST compact managed LanceDB fragments and prune versions older than `LANCEDB_RETENTION_DAYS` (default `7`, `delete_unverified=False`) alongside Apache Iceberg compaction with isolated step/table error handling, concurrent-write safety, and secure `0600` shell-escaped `/etc/compactor.env` persistence supporting cloud IAM/STS (`AWS_SESSION_TOKEN`).
- **FR-041 (Direct-Access Consumer Contract & E2E Verification)**: The stack MUST expose a standardized direct-access configuration contract (`LANCEDB_URI`, `LANCEDB_BUCKET`, `S3_ENDPOINT`, `S3_REGION`, `S3_PATH_STYLE_ACCESS`, `LANCEDB_ALLOW_HTTP`, `AWS_*`) and an automated end-to-end verification suite (`make test-lancedb`) using a domain-agnostic example schema (`examples/lancedb/`) covering bootstrap, multi-batch writes, vector/FTS/hybrid retrieval, compaction with concurrent reads, and cleanup.

### Acceptance Scenarios

- **Scenario 7.1 — Domain-Agnostic LanceDB Lifecycle & Hybrid Search**
  - **Given** `kubo-datastack` is running with `minio-init` and `compactor`,
  - **When** an operator or CI runs `make test-lancedb`,
  - **Then** storage is verified, `sample_documents` is created from its declarative JSON schema, multi-batch rows are ingested and indexed, vector + FTS + hybrid queries return expected matches, compaction preserves live row counts under concurrent reads, and cleanup drops the table with exit code `0`.
- **Scenario 7.2 — Bucket Isolation & Schema Validation Guardrails**
  - **Given** a configuration where `LANCEDB_BUCKET == S3_BUCKET` OR a declarative JSON schema with missing vector `dimension` or unknown keys,
  - **When** bootstrap or `create-table` runs,
  - **Then** bootstrap fails non-zero protecting the Iceberg `warehouse` bucket, and invalid schemas exit with code `2`.


---

## Domain 8: PostgreSQL 16 + Apache AGE & Context Engine Integration

### Functional Requirements

- **FR-042 (PostgreSQL 16 + Apache AGE Image & Scoped Preload)**: The PostgreSQL container image MUST ship PostgreSQL 16 with the Apache AGE extension installed and preloaded specifically for the `context_engine` database via `ALTER DATABASE context_engine SET session_preload_libraries = 'age'` (avoiding cluster-wide `ProcessUtility_hook` interference with `lakekeeper` or `oltp` DDL) while preserving `wal_level = logical` for CDC replication.
- **FR-043 (Idempotent Context Engine Database, Roles & AGE Graph Bootstrap)**: Database initialization MUST idempotently provision the `context_engine` database, the read-write role (`context_engine_rw`) with full ownership of `context_graph` and `ag_catalog` privileges, the strictly read-only role (`context_engine_ro`), and the `context_graph` Apache AGE graph using externally supplied environment secrets (zero hardcoded SQL passwords) whenever `ENABLE_CONTEXT_ENGINE=true` (default `true` in local dev, `false` in Day-1 production so unused Context Engine initialization is skipped unless opted in), supporting idempotent re-runs and password rotation without re-creating the cluster; health verification (`make test-age`) MUST verify AGE readiness and query service health.

### Acceptance Scenarios

- **Scenario 8.1 — Apache AGE & Context Engine Role Verification**
  - **Given** `kubo-datastack` is running with the PG16 + Apache AGE container,
  - **When** an operator runs `make test-age`,
  - **Then** the `context_engine` database, `context_graph` AGE graph, and `context_engine_rw` / `context_engine_ro` roles are verified and the check exits 0.

---

## Domain 9: Day-1 Production Profile, Encrypted Backups & Scheduled Maintenance

### Functional Requirements

- **FR-044 (Day-1 Minimal Production Profile)**: The system MUST provide a dedicated Day-1 production deployment profile targeting a single 2 GB RAM shared VPS that runs only Day-1 core services (PostgreSQL 16 + Apache AGE and scheduled one-shot maintenance/backup jobs under `profiles: ["ops"]`) and omits RisingWave, Lakekeeper, Iceberg compactors, and local MinIO, enforcing container hardening (`security_opt: ["no-new-privileges:true"]` and `cap_drop: ["ALL"]`, with minimal `CHOWN`/`SETUID`/`SETGID`/`DAC_OVERRIDE`/`FOWNER` capabilities on `postgres`).
- **FR-045 (Day-1 PostgreSQL Memory, Timeouts & VPS Tuning)**: In Day-1 production mode, PostgreSQL 16 MUST enforce a container memory limit of `384M` (coordinating with `elderly-microservices` `1,152M` for a `1,536M` always-on budget on a 2 GB VPS; one-shot `backup` capped at `192M` and `lancedb-compactor` capped at `384M` MUST run on staggered non-overlapping schedules with 1–2 GB host swap `vm.swappiness=10` recommended) and memory/connection/timeout tuning parameters (`shared_buffers = 96MB`, `max_connections = 35`, `temp_buffers = 4MB`, `statement_timeout = '30s'`, `lock_timeout = '5s'`, `idle_in_transaction_session_timeout = '60s'`) so it operates reliably without OOM kills or starving co-located services.
- **FR-046 (Day-1 Internal-Only Network Binding)**: In Day-1 production mode, PostgreSQL MUST bind exclusively to an internal private Docker network shared with authorized sibling services and MUST NOT publish any port on host `0.0.0.0`.
- **FR-047 (Mandatory TLS for Day-1 PostgreSQL)**: In Day-1 production mode, PostgreSQL MUST require TLS for all client connections and reject non-TLS (`hostnossl` / `sslmode=disable`) network connections at authentication time.
- **FR-048 (Least-Privilege Service Roles & Idempotent Rotation)**: Day-1 production database initialization MUST idempotently provision separate, non-superuser roles with distinct least-privilege permissions for `elderly-microservices`, `kubo-agents`, and database migrations, using explicitly provided environment secrets (zero hardcoded passwords in SQL or scripts). Application services MUST NOT connect as the PostgreSQL superuser, and re-running initialization or role-sync scripts against an existing data volume MUST NOT fail on already-existing roles/databases and MUST support rotating role passwords cleanly without re-creating the cluster.
- **FR-049 (Disable Logical Replication in Day-1 Mode)**: In Day-1 production mode, PostgreSQL MUST disable logical replication (`wal_level = replica`, with logical replication slots/senders disabled or minimized) and MUST NOT apply `REPLICA IDENTITY FULL` to application tables, eliminating unnecessary WAL retention and disk bloat until Phase 2 is enabled.
- **FR-050 (Automated Encrypted Nightly Backups to Cloudflare R2)**: The system MUST provide an automated nightly PostgreSQL backup job that produces a consistent compressed database backup, encrypts it client-side using an operator-supplied encryption key before transfer, and uploads the encrypted archive with an integrity checksum to Cloudflare R2 over HTTPS. If the encryption key or R2 credentials are missing or invalid, the job MUST fail fast with a non-zero exit status and clear diagnostic output without uploading unencrypted data.
- **FR-051 (Backup Retention Pruning & Temporary File Cleanup)**: After a nightly backup upload succeeds, the backup job MUST prune remote backup archives older than the configured retention window (default 14 days), and MUST unconditionally delete temporary local backup artifacts on both success and failure to prevent VPS disk exhaustion.
- **FR-052 (Documented Restore Verification)**: The repository MUST provide a repeatable restore verification procedure and helper command enabling operators to download an encrypted backup from Cloudflare R2, verify its integrity checksum, decrypt it with the operator's decryption key, restore it into an isolated verification database, and validate schema and row-count fidelity. The GitHub Actions restore verification workflow (`verify-restore.yml`, `age`-encrypted archives) MUST fail closed with exit code `2` whenever any required secret (`BACKUP_R2_ENDPOINT`, `BACKUP_R2_ACCESS_KEY_ID`, `BACKUP_R2_SECRET_ACCESS_KEY`, `BACKUP_AGE_IDENTITY`) is missing in `production-restore-verify`, except on weekly `schedule` runs when all four secrets are unset AND the explicit pre-launch opt-in variable `ALLOW_UNCONFIGURED_SCHEDULE_SKIP=true` is set (in which case it skips cleanly with a diagnostic notice).
- **FR-053 (Production Cloudflare R2 Contract for LanceDB)**: The Day-1 production profile and environment template MUST configure Cloudflare R2 (`kubo-lancedb` bucket, HTTPS-only, `auto` region, path-style/endpoint settings) as the production object store for `kubo-agents` LanceDB while enforcing bucket isolation so LanceDB compaction never targets the Iceberg warehouse or PostgreSQL backup bucket.
- **FR-054 (Scheduled Daily One-Shot LanceDB Compaction)**: In Day-1 production mode, LanceDB compaction MUST execute as a scheduled daily one-shot job (compacting eligible tables, pruning versions older than the configured retention period, default `LANCEDB_RETENTION_DAYS=7`, and exiting cleanly with zero persistent idle memory footprint) rather than running an always-on 512 MB daemon container. The GitHub Actions compaction workflow (`lancedb-compaction.yml`) MUST fail closed with exit code `2` whenever any required secret (`R2_S3_ENDPOINT`, `LANCEDB_R2_ACCESS_KEY_ID`, `LANCEDB_R2_SECRET_ACCESS_KEY`) is missing in `production-lancedb`, except on daily `schedule` runs when all three secrets are unset AND the explicit pre-launch opt-in variable `ALLOW_UNCONFIGURED_SCHEDULE_SKIP=true` is set (in which case it skips cleanly with a diagnostic notice).

### Acceptance Scenarios

- **Scenario 9.1 — Minimal, Memory-Bounded, Network-Isolated Day-1 Startup**
  - **Given** a Day-1 production environment configured with required secrets and TLS certificates,
  - **When** the Platform Operator starts the Day-1 production profile,
  - **Then** PostgreSQL 16 starts with a `384M` memory ceiling and hardened container security options (`no-new-privileges:true`, `cap_drop: ["ALL"]` with minimal required capabilities), binds exclusively to the internal private network with zero host `0.0.0.0` port bindings, and does not launch RisingWave, Lakekeeper, MinIO, or an always-on compactor service.
- **Scenario 9.2 — Mandatory TLS & Least-Privilege Role Enforcement**
  - **Given** the Day-1 PostgreSQL instance is running,
  - **When** `elderly-microservices`, `kubo-agents`, or the migration runner connects,
  - **Then** encrypted (TLS) connections succeed under their respective least-privilege roles, unencrypted (`sslmode=disable`) connections are rejected, and application roles cannot perform superuser or cross-service administrative actions.
- **Scenario 9.3 — Logical Replication Disabled in Day-1 Mode**
  - **Given** the Day-1 PostgreSQL instance is running,
  - **When** an operator inspects write-ahead logging and table replication settings,
  - **Then** logical replication is disabled (`wal_level = replica`) and `REPLICA IDENTITY FULL` is not applied.
- **Scenario 9.4 — Fail-Fast Missing Secrets & Idempotent Role Password Rotation**
  - **Given** required database or role secrets are missing from the Day-1 environment configuration,
  - **When** the Platform Operator attempts to start the Day-1 profile,
  - **Then** startup fails fast with a clear error rather than falling back to default or empty credentials; conversely, re-running role synchronization with rotated passwords against an existing volume updates role credentials cleanly without error.
- **Scenario 9.5 — Automated Encrypted Nightly Backup, Retention Pruning & Failure Cleanup**
  - **Given** the Day-1 production database is running with valid R2 backup credentials and an encryption key configured,
  - **When** the scheduled nightly backup job runs (or is invoked on demand),
  - **Then** a consistent PostgreSQL backup is created, encrypted client-side before upload, stored in Cloudflare R2 with a checksum, old backups beyond the configured retention period are pruned, and temporary local dump artifacts are deleted unconditionally on both success and failure (exiting non-zero without uploading unencrypted data if credentials or encryption keys are missing/invalid).
- **Scenario 9.6 — Verified End-to-End Backup Restore from Cloudflare R2**
  - **Given** an encrypted backup object exists in Cloudflare R2,
  - **When** an operator executes the documented restore verification procedure using the decryption key,
  - **Then** the backup downloads, passes integrity verification, decrypts cleanly, restores into an isolated verification target without errors, and matches the expected database schemas and row counts; when triggered via GitHub Actions without secrets, it fails closed with exit code `2` unless running on `schedule` with all 4 secrets unset and `ALLOW_UNCONFIGURED_SCHEDULE_SKIP=true`.
- **Scenario 9.7 — Production R2 LanceDB Bucket Isolation & Daily One-Shot Compaction**
  - **Given** `kubo-agents` is configured with the Day-1 production Cloudflare R2 contract targeting `kubo-lancedb` over HTTPS,
  - **When** the daily LanceDB compaction job runs,
  - **Then** bucket isolation is verified against backup and analytics buckets, eligible LanceDB tables are compacted and old versions pruned, and the job container exits cleanly with zero persistent idle memory footprint; when triggered via GitHub Actions without secrets, it fails closed with exit code `2` unless running on `schedule` with all 3 secrets unset and `ALLOW_UNCONFIGURED_SCHEDULE_SKIP=true`.

---

## Domain 10: Phase-2 Analytics Hardening, Container Supply Chain & CI Security

### Functional Requirements

- **FR-055 (Eliminate Hardcoded Fallback Secrets)**: The system MUST remove all hardcoded fallback encryption keys (including the default Lakekeeper encryption key) and all hardcoded SQL role passwords (including Context Engine role creation passwords) across cloud compose profiles, initialization SQL, and operational scripts.
- **FR-056 (Fail-Fast Explicit Environment Secrets)**: Starting the Day-1 production profile or the deferred Phase-2 cloud analytics profile MUST fail fast with a clear error naming the missing secret(s) if any required secret environment variable is unset or empty, while preserving localhost-only developer workflows.
- **FR-057 (Private/Loopback-Only Port Bindings in Phase-2 Cloud Profile)**: All ports exposed by services in the deferred Phase-2 cloud analytics profile (PostgreSQL, Lakekeeper, RisingWave SQL, RisingWave dashboard) MUST bind exclusively to loopback (`127.0.0.1`) or remain internal-only on a private Docker network, never `0.0.0.0`.
- **FR-058 (Explicit Non-PHI CDC Table Allowlist)**: Phase-2 CDC pipeline synchronization MUST replace `--schema all` auto-ingestion with an explicit, operator-configured allowlist of approved non-PHI schema-qualified tables so sensitive/PHI tables cannot be inadvertently replicated into RisingWave or Iceberg. If the allowlist is empty, unset, or references a non-existent table or a table without a primary key, sync MUST fail or skip explicitly with a clear diagnostic rather than falling back to `--schema all`.
- **FR-059 (Non-Root Custom Containers)**: Every custom container image in `kubo-datastack` (e.g., PostgreSQL+AGE, compactor, backup runner, bucket initializer) MUST execute its runtime process as a non-root user (non-zero UID) with minimal filesystem permissions required for its task.
- **FR-060 (Pinned Container Image Versions)**: All container images across compose files and Dockerfiles MUST reference explicit, immutable version tags with zero `:latest` tags.
- **FR-061 (Pinned Python Dependencies)**: All Python packages installed in custom container images or scheduled maintenance workflows MUST be pinned to exact versions in a tracked requirements manifest.
- **FR-062 (Automated CI Security & Lint Gates)**: The repository MUST enforce automated CI checks on pull requests and main-branch pushes that validate compose configurations, lint shell scripts, Python code, and Dockerfiles, scan for hardcoded secrets, and verify pinned versions and security guardrails, while preserving local development compatibility.

### Acceptance Scenarios

- **Scenario 10.1 — Phase-2 Cloud Fail-Fast Secret Enforcement**
  - **Given** the Phase-2 cloud analytics profile is invoked without explicitly setting the Lakekeeper encryption key, database role passwords, or object storage credentials,
  - **When** configuration validation or container startup runs,
  - **Then** startup fails immediately with an error naming the missing required secret(s) and never falls back to a hardcoded default value.
- **Scenario 10.2 — Phase-2 Cloud Loopback/Private-Only Port Bindings**
  - **Given** the Phase-2 cloud analytics profile is started with valid secrets,
  - **When** network port bindings are inspected,
  - **Then** every internal service port (PostgreSQL, Lakekeeper, RisingWave SQL, RisingWave dashboard) is bound exclusively to loopback (`127.0.0.1`) or an internal private network, never `0.0.0.0`.
- **Scenario 10.3 — Explicit Non-PHI CDC Table Allowlist Enforcement**
  - **Given** an operator initializes or synchronizes the CDC pipeline in Phase-2 mode,
  - **When** table registration runs with a configured allowlist (or with an empty/unset/invalid allowlist),
  - **Then** only tables explicitly listed in the non-PHI allowlist are registered, unapproved/PHI tables are never auto-ingested via `--schema all`, and empty/unset/invalid entries fail or skip explicitly with a clear diagnostic.
- **Scenario 10.4 — Non-Root Containers, Pinned Versions & Automated CI Security/Lint Gates**
  - **Given** all custom container images, compose files, Dockerfiles, and Python dependency manifests in `kubo-datastack`,
  - **When** images are built and the CI security and lint pipeline runs on a pull request,
  - **Then** every custom container runs as a non-root UID, zero `:latest` image tags exist, all Python dependencies are pinned to exact versions, and all lint, secret-scanning, compose validation, and security guardrail gates execute and block merge on any failure.

---

## Domain 11: Unified Production Schema Bootstrap & Private GHCR Publishing

### Functional Requirements

- **FR-063 (Pre-Created Domain Schemas & `agents.sessions` Least-Privilege Bootstrap)**: `docker/postgres/init-prod-roles.sh` MUST grant `CONNECT, CREATE ON DATABASE` to `migrator` (required by PostgreSQL 16 for idempotent `CREATE SCHEMA IF NOT EXISTS` migrations) and `CONNECT`-only to `api_app`/`agents_app`, and MUST idempotently pre-create all 13 `elderly-microservices` domain schemas (`auth`, `institution`, `patient`, `association`, `assessment`, `activity`, `nutrition`, `mood`, `memory`, `media`, `audit`, `telemetry`, `notification`) and `agents.sessions` (including `idx_agents_sessions_tenant_patient` and `idx_agents_sessions_tenant_updated`) owned by `migrator`, granting DML-only privileges and default privileges to `api_app` (on domain schemas) and `agents_app` (on `agents`) while revoking cross-service and `PUBLIC` access.
- **FR-064 (Private GHCR Publishing, Log Rotation & TCP Readiness Probe)**: `.github/workflows/publish-ghcr.yml` MUST publish private `linux/amd64` GHCR images (`kubo-datastack-postgres:16-age`, `kubo-datastack-backup:prod`, `kubo-datastack-compactor:prod` + `sha-<short>`) gated by `make lint-security` and Trivy; `docker-compose.prod.yml` MUST default to those configurable GHCR refs, enforce `json-file` log rotation (`10m` × 3), and probe `pg_isready -h 127.0.0.1` to prevent Unix-socket startup races.
