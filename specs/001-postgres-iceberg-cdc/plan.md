# Implementation Plan: Generic Pipeline Management for Postgres CDC to Iceberg on S3

**Branch**: `001-postgres-iceberg-cdc` | **Date**: 2026-10-02 | **Spec**: [spec.md](./spec.md)  
**Input**: Feature specification from `specs/001-postgres-iceberg-cdc/spec.md` with requirement for generic application table management and modular test data.

## Summary

Refactor and enhance the data stack into a generic, application-agnostic platform. Replace hardcoded SQL table definitions with a dynamic **Generic Pipeline Manager** (`scripts/manage_pipeline.py` and CLI commands) that introspects PostgreSQL system catalogs (`information_schema`, `pg_catalog`) to automatically discover columns, data types, and primary key constraints for any application table. The manager automatically enables logical replication, sets `REPLICA IDENTITY FULL`, adds the table to the CDC publication, and generates and deploys the corresponding RisingWave native CDC source table and Lakekeeper Iceberg sink. Existing SQL scripts are refactored into modular test data fixtures under `examples/ecommerce/` to demonstrate and verify multi-table streaming and compaction.

## Technical Context

**Language/Version**: Python 3.8+ (pipeline manager CLI), SQL, Bash (POSIX compliant), Docker Compose (v2.20+)  
**Primary Dependencies**: PostgreSQL 16 (Alpine), RisingWave v2.1.0, Lakekeeper (Rust-based Apache Iceberg REST Catalog), MinIO (local S3 emulation)  
**Storage**: PostgreSQL (OLTP WAL), Object Storage (MinIO for local development; AWS S3 / Cloudflare R2 / GCS for cloud deployments)  
**Testing**: End-to-end integration and row reconciliation test suite (`scripts/test_reconciliation.sh`) running against modular test fixtures (`examples/ecommerce/`)  
**Target Platform**: Linux containers on Docker / Docker Compose; MicroVMs (Fly.io, AWS Firecracker) with 2–4 GB RAM  
**Project Type**: Generic Data Platform Infrastructure, Dynamic Pipeline Generator & CLI  
**Performance Goals**: Dynamic table registration in < 2 seconds; sub-60s streaming ingestion latency; memory footprint ≤ 2.5 GB RAM total  
**Constraints**: Zero JVM dependencies; zero hardcoded application schemas in core engine; clean separation between infrastructure and test data; dual local (MinIO) and cloud (native S3) deployment artifacts  
**Scale/Scope**: Arbitrary application tables supported dynamically with single/composite primary keys and rich PostgreSQL data types  

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **Generic & Application-Agnostic**: PASS. Core pipeline does not embed domain-specific schemas; introspection engine manages any PostgreSQL table dynamically.
- **Simplicity & MicroVM Efficiency**: PASS. Native RisingWave Postgres CDC (brokerless) and Lakekeeper (Rust binary, <50MB RAM), avoiding Java/JVM heavyweight footprints.
- **Modularity & Cloud Portability**: PASS. Separated local MinIO profile (`docker-compose.yml`) from cloud object storage profile (`docker-compose.cloud.yml`).
- **Test Data Separation**: PASS. E-commerce schema moved to `examples/ecommerce/` as a verifiable test fixture.

## Project Structure

### Documentation (this feature)

```text
specs/001-postgres-iceberg-cdc/
├── spec.md              # Feature specification and clarified requirements
├── plan.md              # This implementation plan
├── research.md          # Architectural decisions on generic schema management
├── data-model.md        # Generic introspection model & e-commerce example model
├── quickstart.md        # Step-by-step developer and external application guide
├── contracts/           # CLI specifications, type mapping matrix, docker specs
│   ├── generic-pipeline-manager-cli.md
│   ├── docker-compose-spec.md
│   ├── cdc-pipeline-ddl.sql
│   └── compaction-interface.md
└── checklists/
    └── requirements.md  # Spec quality validation checklist
```

### Source Code (repository root)

```text
.
├── Makefile                              # Central command runner (up, up-cloud, register-table, sync-all, list-tables, compact, test)
├── docker-compose.yml                    # Local full-stack orchestration with MinIO
├── docker-compose.cloud.yml              # Cloud deployment orchestration without MinIO (native S3)
├── .env.example                          # Default environment variables for local MinIO stack
├── .env.cloud.example                    # Template environment variables for cloud S3 deployments
├── config/
│   ├── postgres/
│   │   └── postgresql.conf               # WAL logical replication configuration (wal_level=logical)
│   └── risingwave/
│       └── risingwave.toml               # Engine memory and storage tuning
├── sql/
│   └── 00_init_cdc_infrastructure.sql   # Generic base setup (publication creation, base catalog config)
├── scripts/
│   ├── manage_pipeline.py                # Generic Python CLI for schema introspection & pipeline management
│   ├── run_compaction.sh                 # Scheduled & on-demand Iceberg compaction runner
│   ├── check_health.sh                   # Healthcheck & observability inspection script
│   └── test_reconciliation.sh            # Automated verification & row-level reconciliation test
├── examples/
│   └── ecommerce/                        # Test data fixtures
│       ├── schema.sql                    # Sample customers, orders, order_items tables
│       └── seed.sql                      # Transactional load mutations (inserts, updates, deletes)
└── docker/
    └── compactor/
        ├── Dockerfile                    # Lightweight Alpine runner for scheduled compaction
        └── crontab                       # Compaction cron definition
```

**Structure Decision**: Clean abstraction between infrastructure orchestrators (`docker-compose*.yml`), the generic schema manager engine (`scripts/manage_pipeline.py`), generic SQL templates (`sql/`), and domain-specific test workloads (`examples/`).

## Complexity Tracking

| Violation | Why Needed | Simpler Alternative Rejected Because |
|---|---|---|
| None | All gates pass cleanly | Introspection avoids duplicating schema definitions in YAML/JSON |
