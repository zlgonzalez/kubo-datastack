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

- `config` — Static runtime configuration for the PostgreSQL OLTP database and RisingWave streaming engine, tuned for MicroVM deployment and native logical CDC replication; **distilled** → `specs/000-product-baseline`
- `docker` — Custom container images and initialization hooks for scheduled Iceberg compaction, MinIO bucket bootstrapping, and Lakekeeper catalog database provisioning; **distilled** → `specs/000-product-baseline`
- `examples` — Sample e-commerce OLTP schema and transactional mutation workload used to demonstrate and test end-to-end CDC ingestion and Iceberg synchronization; **distilled** → `specs/000-product-baseline`
- `scripts` — Operational CLI, orchestration, compaction, health-check, and verification scripts managing the PostgreSQL CDC to RisingWave to Lakekeeper Iceberg pipeline; **distilled** → `specs/000-product-baseline`
- `sql` — Declarative SQL definitions for the generic PostgreSQL CDC publication and the RisingWave telemetry streaming pipeline into Apache Iceberg; **distilled** → `specs/000-product-baseline`

---

## config
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `config/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=config sha=5d4e083c657f2514439707c63b42c8074aef609d -->

Static runtime configuration for the PostgreSQL OLTP/AGE database and RisingWave streaming engine, tuned for MicroVM deployment, native logical CDC replication, and Apache AGE preloading. At a glance:

- **PostgreSQL CDC & AGE tuning** — Configures logical WAL replication (`wal_level = logical`, 10 replication slots/senders), `shared_preload_libraries = 'age'`, and MicroVM memory limits (`shared_buffers = 128MB`, `max_connections = 50`).
- **RisingWave engine tuning** — Sets streaming checkpoint cadence (`checkpoint_interval_ms = 10000`, `min_checkpoint_interval_ms = 1000`), shared storage buffers, and barrier reads for batch queries.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-005). Do not restate those details here — this section indexes the spec.
---

## docker
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `docker/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=docker sha=934d446371593c92be4a4da71520755c1d0dd898 -->

Custom container images and initialization hooks for PostgreSQL 16 + Apache AGE, scheduled Iceberg/LanceDB compaction, MinIO bucket bootstrapping, and Lakekeeper/Context Engine database provisioning. At a glance:

- **PostgreSQL 16 + Apache AGE image & init** — Builds PG16 with Apache AGE (`docker/postgres/Dockerfile`) and idempotently provisions `context_engine`, `context_engine_rw`/`context_engine_ro`, and `context_graph` (`init-context-engine.sql`).

- **Compactor daemon image** — Builds a Python 3.12 image with `pyiceberg`, `pyarrow`, `duckdb` (`httpfs`/`iceberg` extensions), `lancedb`, `boto3`, `psql`, and `cron`, safely writing shell-escaped runtime env vars to `0600` `/etc/compactor.env` (preserving cloud IAM/STS).
- **Compaction schedule** — Defaults to hourly execution of `/scripts/run_compaction.sh` via cron (overridable by validated `$COMPACT_CRON`).
- **MinIO bucket bootstrap** — Alpine container that polls MinIO liveness (bounded retries), enforces `LANCEDB_BUCKET != S3_BUCKET`, and idempotently creates both `s3://${S3_BUCKET}` and `s3://${LANCEDB_BUCKET}`.
- **Lakekeeper catalog DB** — PostgreSQL init SQL that creates the dedicated `lakekeeper` database for the Iceberg REST catalog.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-001, FR-004, FR-027). Do not restate those details here — this section indexes the spec.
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
<!-- blueprint:code path=scripts sha=580162ebb8c842a223b3b96f2af561668b9b9f85 -->

Operational CLI, orchestration, compaction, health-check, and verification scripts managing the PostgreSQL CDC to RisingWave to Lakekeeper Iceberg pipeline, managed LanceDB, and Apache AGE Context Engine checks (`check_context_engine.sh`). At a glance:

- **Dynamic pipeline manager** — Introspects PostgreSQL schemas, maps types (`PG_TO_RW_TYPE_MAP`), bootstraps the Lakekeeper warehouse, and manages `register-table`, `sync-all`, `list-tables`, `drop-table`, `compact-table`, and `ensure-warehouse`.
- **Initialization & seeding** — `init_pipeline.sh` bootstraps the CDC publication and syncs all schemas; `seed_data.sh` applies the e-commerce schema, syncs RisingWave, and loads sample mutations.
- **Iceberg & LanceDB compaction & cleanup** — `run_compaction.sh` vacuums active RisingWave Iceberg sinks, runs `compact_lakekeeper.py` for Iceberg compaction/expiration, and runs `compact_lancedb.py` for managed LanceDB fragment compaction and 7-day retention pruning (`delete_unverified=False`).
- **Managed LanceDB CLI** — `manage_lancedb.py` provides domain-agnostic `ensure-storage`, `create-table` (declarative JSON schema), `list-tables`, `inspect-table`, `create-index`, `compact-table`, and `drop-table` subcommands with host/container fallback.
- **Health & reconciliation tests** — `check_health.sh` inspects container status, `pg_replication_slots`, Lakekeeper HTTP health, table sync matrix, and managed LanceDB storage/tables; `test_reconciliation.sh` verifies row-count parity across all `pg_cdc_publication` tables, and `test_lancedb.sh` verifies end-to-end LanceDB lifecycle, hybrid search, and concurrent-read compaction.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-007–FR-028, FR-033–FR-036). Do not restate those details here — this section indexes the spec.
---

## sql
<!-- blueprint:section state=distilled owner=specs/000-product-baseline -->
> **Distilled — owned by `specs/000-product-baseline` (implemented at `sql/`).** The full behavioral detail lives in that canonical baseline spec, which is the source of truth. This section is a summary + index.
<!-- blueprint:code path=sql sha=e2711d9a6c38751051c0963dd6f69e7ec692f543 -->

Declarative SQL definitions for the generic PostgreSQL CDC publication and the RisingWave telemetry streaming pipeline into Apache Iceberg. At a glance:

- **CDC publication bootstrap** — Idempotently creates the `pg_cdc_publication` logical publication in PostgreSQL.
- **Telemetry streaming views** — Declares `pg_cdc_source`, watermarked CDC table `telemetry_telemetry_event_staging_source`, and 5-minute tumbling materialized views (`mv_error_spikes_5m`, `mv_network_p95_5m`) with serving indexes.
- **Iceberg telemetry sink** — Streams telemetry events via append-only `iceberg_telemetry_sink` to the Lakekeeper REST catalog (`telemetry.events`) backed by MinIO/S3.

For behavioral requirements and acceptance scenarios, see `specs/000-product-baseline/spec.md` (FR-011, FR-029–FR-032). Do not restate those details here — this section indexes the spec.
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

<!-- blueprint:relation from=docker to=scripts kind=uses evidence=docker/compactor/Dockerfile#run_compaction.sh -->
<!-- blueprint:relation from=scripts to=docker kind=uses evidence=scripts/run_compaction.sh#/etc/compactor.env -->
<!-- blueprint:relation from=scripts to=examples kind=uses evidence=scripts/seed_data.sh#examples/ecommerce/schema.sql -->
<!-- blueprint:relation from=scripts to=sql kind=uses evidence=scripts/init_pipeline.sh#00_init_cdc_infrastructure.sql -->
