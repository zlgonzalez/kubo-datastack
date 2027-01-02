# kubo-datastack Blueprint

**Status**: Living document — the authoritative backlog + architecture map for this project.

<!--
  HOW THIS DOCUMENT WORKS
  =======================
  Decreasing-detail map. Sections are DETAILED (backlog: design pending), SETTLED
  (digest + pointer; owner is a feature spec specs/<slug> or the CODE itself —
  brownfield), or CONTEXT (framing; never backlog). Ground truth is the filesystem;
  the machine-readable provenance markers under each heading are what the oracle
  reads — banners and prose are cosmetic. To change a code-owned slice:
  /speckit.specify it as usual; distill collapses its section when the spec ships.
  STRUCTURE IS COMPUTED (blueprint-slice.sh scaffold), never improvised: to change
  the cut, edit blueprint-config.yml and re-derive; the check gate validates
  structural conformance.
-->

## Table of Contents

- `config` — Static runtime configuration for Day-1 production PostgreSQL (2 GB VPS, TLS, `wal_level = replica`), local/Phase-2 PostgreSQL CDC & RisingWave tuning, and the explicit Phase-2 non-PHI CDC table allowlist; **distilled** → `specs/000-product-baseline`
- `docker` — Hardened, pinned, non-root custom container images and initialization hooks for PostgreSQL 16 + Apache AGE (with least-privilege prod & parameterized Context Engine roles), encrypted R2 backup/restore, scheduled Iceberg/LanceDB compaction, MinIO bucket bootstrapping, and Lakekeeper catalog DB provisioning; **distilled** → `specs/000-product-baseline`
- `examples` — Sample e-commerce OLTP schema and transactional mutation workload used to demonstrate and test end-to-end CDC ingestion and Iceberg synchronization; **distilled** → `specs/000-product-baseline`
- `scripts` — Operational CLI, orchestration, encrypted R2 backup/restore, one-shot/scheduled compaction, role synchronization, static security invariant checks, health-check, and verification scripts managing Day-1 production, managed LanceDB, and the Phase-2 CDC-to-Iceberg pipeline; **distilled** → `specs/000-product-baseline`
- `sql` — Declarative SQL definitions for the generic PostgreSQL CDC publication and the env-parameterized RisingWave telemetry streaming pipeline into Apache Iceberg; **distilled** → `specs/000-product-baseline`
- `tests` — Python unit and security contract test suites covering Day-1 production profile invariants, GitHub Actions workflow configuration guards, Iceberg snapshot retention parsing, and Phase-2 non-PHI CDC allowlist/identifier enforcement; **distilled** → `specs/000-product-baseline`

---

## config
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `config/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=config sha=92df28c3b09d0b87df26718a0cea750b66c67849 -->

Static runtime configuration for Day-1 production PostgreSQL (2 GB VPS), local/Phase-2 PostgreSQL CDC and RisingWave streaming engine tuning, and the Phase-2 non-PHI CDC allowlist. At a glance:

- **Day-1 production PostgreSQL tuning & TLS auth** — `config/postgres/postgresql.prod.conf` disables logical replication (`wal_level = replica`), enables mandatory TLS (`ssl = on`, `TLSv1.2+`), sets safety timeouts (`statement_timeout = '30s'`, `lock_timeout = '5s'`, `idle_in_transaction_session_timeout = '60s'`), and bounds memory for a 2 GB shared VPS (`shared_buffers = 96MB`, `max_connections = 35`, `temp_buffers = 4MB`, `384M` container limit); `config/postgres/pg_hba.prod.conf` enforces `hostssl` + `scram-sha-256` and rejects `hostnossl`.
- **Phase-2 non-PHI CDC allowlist** — `config/cdc_allowlist.example.txt` defines the explicit schema-qualified non-PHI table allowlist replacing `--schema all` auto-ingestion.
- **Local / Phase-2 PostgreSQL CDC & RisingWave tuning** — `config/postgres/postgresql.conf` configures logical WAL replication (`wal_level = logical`, 10 replication slots/senders) and MicroVM memory limits; RisingWave config sets streaming checkpoint cadence (`checkpoint_interval_ms = 10000`, `min_checkpoint_interval_ms = 1000`), shared storage buffers, and barrier reads for batch queries.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-005, FR-045–FR-047, FR-049, FR-058). Do not restate those details here — this section indexes the spec.
---

## docker
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `docker/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=docker sha=1aa0b52072cd62ffbb0ce71179d28b89989c2743 -->

Hardened, version-pinned, non-root custom container images and initialization hooks for PostgreSQL 16 + Apache AGE, encrypted R2 backups, scheduled Iceberg/LanceDB compaction, MinIO bucket bootstrapping, and Lakekeeper/Context Engine database provisioning. At a glance:

- **PostgreSQL 16 + Apache AGE image & least-privilege init** — Builds pinned PG16 with Apache AGE (`docker/postgres/Dockerfile`, runs as non-root `postgres`), idempotently provisions Day-1 least-privilege service roles (`migrator`, `api_app`, `agents_app`), 13 domain schemas, and `agents.sessions` indexes (`idx_agents_sessions_tenant_patient`, `idx_agents_sessions_tenant_updated`) via `init-prod-roles.sh`, and conditionally provisions `context_engine`, `context_engine_rw`/`context_engine_ro`, and `context_graph` via `ENABLE_CONTEXT_ENGINE`-gated, env-parameterized `init-context-engine.sh` + `init-context-engine.sql` (default `false` in prod, `true` in dev; zero hardcoded SQL passwords).
- **Encrypted R2 backup & restore image** — `docker/backup/Dockerfile` builds a pinned, non-root image with `pg_dump`, `age`/`gpg`, and AWS CLI v2 for one-shot nightly encrypted PostgreSQL backups to Cloudflare R2 (`kubo-backups`) and restore verification.
- **Hardened compactor image** — `docker/compactor/Dockerfile` builds a pinned `python:3.12.9-slim-bookworm` non-root image with exact pinned `requirements.txt` (`pyiceberg`, `pyarrow`, `duckdb`, `lancedb`, `boto3`), `psql`, and `supercronic` (replacing root `cron`), safely writing shell-escaped runtime env vars to `0600` `/etc/compactor.env` (preserving cloud IAM/STS) and supporting both scheduled Phase-2 compaction and Day-1 one-shot R2 LanceDB compaction.
- **MinIO bucket bootstrap** — Pinned `alpine:3.20.6` non-root container (`docker/minio-init/Dockerfile`) that polls MinIO liveness (bounded retries), enforces `LANCEDB_BUCKET != S3_BUCKET`, and idempotently creates both `s3://${S3_BUCKET}` and `s3://${LANCEDB_BUCKET}`.
- **Lakekeeper catalog DB** — PostgreSQL init SQL that creates the dedicated `lakekeeper` database for the Iceberg REST catalog.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-001, FR-004, FR-027, FR-042–FR-044, FR-048, FR-050, FR-055, FR-059–FR-061). Do not restate those details here — this section indexes the spec.
---

## examples
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `examples/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=examples sha=0f80352258ffa2e7ec6fcc7cd9561c411f171c2c -->

Sample e-commerce OLTP schema and transactional mutation workload used to demonstrate and test end-to-end CDC ingestion and Iceberg synchronization. At a glance:

- **Application schema** — Defines relational `public.customers`, `public.orders`, and `public.order_items` tables with primary keys and cascading foreign keys.
- **Mutation workload** — Seeds rows with `ON CONFLICT` upserts, executes `UPDATE` statements, and deletes `ord-009` to exercise CDC insert, update, and delete propagation.
- **LanceDB sample dataset** — `examples/lancedb/` provides a domain-agnostic declarative JSON schema (`sample_documents.schema.json`) and multi-batch seed/hybrid-search verifier (`seed_sample.py`).

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-034). Do not restate those details here — this section indexes the spec.
---

## scripts
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `scripts/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=scripts sha=4c42786bd91d6e325db5884d821364678f20bb28 -->

Operational CLI, orchestration, encrypted R2 backup/restore, compaction, role synchronization, static security invariant checks, health-check, and verification scripts managing Day-1 production, managed LanceDB, Apache AGE Context Engine checks (`check_context_engine.sh`), and the Phase-2 CDC-to-Iceberg pipeline. At a glance:

- **Day-1 backup, restore & role management** — `backup_postgres.sh` creates client-side `age`/`gpg`-encrypted PostgreSQL dumps uploaded with SHA-256 checksums to Cloudflare R2 (`kubo-backups`, 14-day retention pruning, unconditional temp cleanup); `verify_restore.sh` downloads, verifies, decrypts, restores, and validates backups; `sync_prod_roles.sh` idempotently reconciles and rotates Day-1 least-privilege role passwords; `test_prod_profile.sh` verifies Day-1 TLS, roles, `wal_level = replica`, memory bounds, and backup/restore.
- **Dynamic pipeline manager & non-PHI allowlist** — `manage_pipeline.py` and `init_pipeline.sh` enforce strict SQL identifier validation and explicit non-PHI table allowlists (`--allowlist` / `--allowlist-file`, replacing `--schema all` auto-ingestion), map PostgreSQL types (`PG_TO_RW_TYPE_MAP`), bootstrap the Lakekeeper warehouse, and manage `register-table`, `sync-all`, `list-tables`, `drop-table`, `compact-table`, and `ensure-warehouse`; `apply_telemetry_pipeline.sh` runs `sql/01_telemetry_streaming_pipeline.sql` with env-parameterized credentials.
- **Iceberg & LanceDB compaction** — `run_compaction.sh` vacuums active RisingWave Iceberg sinks, runs `compact_lakekeeper.py` (honoring `RETENTION_DAYS` cutoff `now(UTC) - timedelta(days=RETENTION_DAYS)` while preserving the live snapshot), and runs `compact_lancedb.py` (`delete_unverified=False`, 7-day retention); `run_lancedb_compaction_job.sh` executes daily one-shot Day-1 LanceDB compaction against Cloudflare R2 (`kubo-lancedb`, HTTPS-only, bucket isolation).
- **Managed LanceDB CLI** — `manage_lancedb.py` provides domain-agnostic `ensure-storage`, `create-table` (declarative JSON schema), `list-tables`, `inspect-table`, `create-index`, `compact-table`, and `drop-table` subcommands with host/container fallback.
- **Security invariants, health & reconciliation tests** — `check_security_invariants.sh` enforces zero `:latest` tags, zero `0.0.0.0` prod/cloud bindings, zero hardcoded fallback secrets, and non-root `USER` across custom Dockerfiles; `check_health.sh`, `test_reconciliation.sh`, and `test_lancedb.sh` verify stack health, CDC row-count parity, and end-to-end LanceDB lifecycle.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-007–FR-028, FR-033–FR-041, FR-048, FR-050–FR-058, FR-062). Do not restate those details here — this section indexes the spec.
---

## sql
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `sql/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=sql sha=bb330e841436f3dbc15f24894f183c7b9e681054 -->

Declarative SQL definitions for the generic PostgreSQL CDC publication and the env-parameterized RisingWave telemetry streaming pipeline into Apache Iceberg. At a glance:

- **CDC publication bootstrap** — Idempotently creates the `pg_cdc_publication` logical publication in PostgreSQL.
- **Telemetry streaming views** — Declares `pg_cdc_source`, watermarked CDC table `telemetry_telemetry_event_staging_source`, and 5-minute tumbling materialized views (`mv_error_spikes_5m`, `mv_network_p95_5m`) with serving indexes, injecting database and S3 credentials via `psql` variables (zero hardcoded secrets).
- **Iceberg telemetry sink** — Streams telemetry events via append-only `iceberg_telemetry_sink` to the Lakekeeper REST catalog (`telemetry.events`) backed by MinIO/S3.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-011, FR-029–FR-032, FR-055). Do not restate those details here — this section indexes the spec.
---

## tests
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `tests/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=tests sha=863d848f229385bfb0623e01853160879e680df3 -->

Python unit and security contract test suites executed locally and by `.github/workflows/security-lint.yml`. At a glance:

- **Day-1 production & security invariants** — `tests/test_day1_and_security_invariants.py` verifies Day-1 PostgreSQL tuning/TLS/role boundaries, non-root pinned Dockerfiles, loopback-only Phase-2 port bindings, fail-fast secret validation in `scripts/run_lancedb_compaction_job.sh`, and fail-closed/opt-in-skip guard contracts in `.github/workflows/lancedb-compaction.yml` and `.github/workflows/verify-restore.yml`.
- **Iceberg retention & CDC allowlist tests** — `tests/test_compact_lakekeeper.py` and `tests/test_manage_pipeline.py` validate `RETENTION_DAYS` cutoff math, SQL identifier regex enforcement, and explicit non-PHI CDC allowlist parsing.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-044–FR-062). Do not restate those details here — this section indexes the spec.
---

## Architecture — subsystem relations
<!-- blueprint:section state=context -->

Rendered from the recovery facts; every edge below is machine-validated by
the check gate (endpoints on the map, evidence tracked in git).

| from | kind | to | why |
|---|---|---|---|
| docker | uses | scripts | Schedules and executes /scripts/run_compaction.sh inside the compactor cron daemon |
| scripts | uses | docker | Sources /etc/compactor.env written by the compactor entrypoint and execs into the compactor container for host-side compaction |
| scripts | uses | examples | Loads the sample e-commerce schema and mutation seed SQL into PostgreSQL for CDC testing |
| scripts | uses | sql | Applies sql/00_init_cdc_infrastructure.sql during pipeline bootstrap and inspects/compacts RisingWave telemetry views and sinks |

<!-- blueprint:relation from=docker to=scripts kind=uses evidence=docker/compactor/entrypoint.sh#run_compaction.sh -->
<!-- blueprint:relation from=scripts to=docker kind=uses evidence=scripts/run_compaction.sh#/etc/compactor.env -->
<!-- blueprint:relation from=scripts to=examples kind=uses evidence=scripts/seed_data.sh#examples/ecommerce/schema.sql -->
<!-- blueprint:relation from=scripts to=sql kind=uses evidence=scripts/init_pipeline.sh#00_init_cdc_infrastructure.sql -->
