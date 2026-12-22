# Implementation Plan: Day-1 Cost-Optimized Production Profile & Phase-2 Analytics Hardening

**Branch**: `017-day1-prod-profile` | **Date**: 2026-12-21 | **Spec**: [spec.md](./spec.md)  
**Input**: Feature specification from `/specs/017-day1-prod-profile/spec.md`

## Summary

Deliver a cost-optimized, security-hardened Day-1 production deployment profile (`docker-compose.prod.yml`) for `kubo-datastack` targeting a single 4 GB shared VPS (≤512 MB RAM for PostgreSQL 16 + Apache AGE, zero host `0.0.0.0` exposure, mandatory TLS + `scram-sha-256`, least-privilege `api_app`/`agents_app`/`migrator`/`context_engine_*` roles, `wal_level = replica` with logical replication disabled), automated `age`/`gpg`-encrypted nightly backups to Cloudflare R2 (`kubo-backups`, 14-day retention) with restore verification, and a daily one-shot LanceDB compaction job targeting Cloudflare R2 (`kubo-lancedb`, `LANCEDB_ALLOW_HTTP=false`). Simultaneously harden the deferred Phase-2 cloud analytics stack (`docker-compose.cloud.yml`, `sql/01_telemetry_streaming_pipeline.sql`, `scripts/manage_pipeline.py`, `scripts/compact_lakekeeper.py`) against accidental insecure launch, pin all container images and Python dependencies, run all custom containers as non-root users, and add automated CI security and lint gates.

## Technical Context

**Language/Version**: Bash (POSIX/GNU Bash 5+), Python 3.12 (compactor & pipeline scripts), SQL (PostgreSQL 16 + Apache AGE, RisingWave SQL), Docker Compose v2, GitHub Actions YAML  
**Primary Dependencies**: PostgreSQL 16 + Apache AGE (`apache/age:release_PG16_1.5.0`), `age` / `gpg`, AWS CLI v2, `supercronic`, pinned Python packages (`pyiceberg`, `pyarrow`, `duckdb`, `lancedb`, `boto3`), pinned RisingWave (`v2.2.2`), pinned Lakekeeper (`v0.15.1`), `shellcheck`, `ruff`, `bandit`, `hadolint`, `gitleaks`  
**Storage**: PostgreSQL 16 (OLTP + `context_engine` Apache AGE on local VPS volume), Cloudflare R2 (`kubo-backups` for encrypted DB dumps, `kubo-lancedb` for `kubo-agents` LanceDB, deferred Iceberg warehouse bucket for Phase 2)  
**Testing**: Existing E2E suite (`.github/workflows/test.yml`: `make test`, `make test-lancedb`, `make compact`, `make test-age`), new Day-1 production profile & backup/restore verification tests (`scripts/test_prod_profile.sh`, `scripts/verify_restore.sh`), Python unit tests for `manage_pipeline.py` identifier/allowlist validation and `compact_lakekeeper.py` `RETENTION_DAYS`, and CI security/lint workflow (`.github/workflows/security-lint.yml`)  
**Target Platform**: Linux VPS (4 GB RAM, Docker Engine + Compose v2) and GitHub Actions (`ubuntu-latest`)  
**Project Type**: Infrastructure / Data Stack (Docker Compose profiles, PostgreSQL/RisingWave configs, operational CLI scripts, CI/CD workflows)  
**Performance Goals**: PostgreSQL steady-state memory ≤512 MB on a 4 GB VPS; 0 MB idle memory for backup and LanceDB compaction jobs; restore verification completes end-to-end in <15 minutes  
**Constraints**: Zero `0.0.0.0` port exposure in prod/cloud profiles; mandatory TLS (`hostssl`) + `scram-sha-256` in Day-1 prod; zero hardcoded secrets/passwords; non-root `USER` in all custom Dockerfiles; zero `:latest` image tags; local dev workflows (`docker-compose.yml`, `make test`) remain intact  
**Scale/Scope**: Single 4 GB VPS Day-1 deployment serving `elderly-microservices` and `kubo-agents`, with safe, hardened Phase-2 analytics expansion path

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

1. **Canonical Sources of Truth Consulted**: Checked `.specify/memory/blueprint.md` and `specs/000-product-baseline/spec.md` (Domains 1–8, FR-001 through FR-043). Notably, this feature directly resolves the baseline `[NEEDS CLARIFICATION]` in `FR-024` (honoring `RETENTION_DAYS` during Iceberg snapshot expiration) and extends Domain 1 (Day-1 production profile), Domain 3 (explicit non-PHI allowlist), Domain 7 (Cloudflare R2 one-shot LanceDB compaction), and Domain 8 (parameterized Context Engine role passwords). **PASS**.
2. **Installed Skills Checked**: Reviewed `risingwave-best-practices` skill for RisingWave streaming SQL (`sql/01_telemetry_streaming_pipeline.sql` preserves `CREATE SOURCE` → `CREATE TABLE ... WATERMARK ... WITH TTL` → `EMIT ON WINDOW CLOSE` MVs → `append-only` sink with `snapshot = 'false'` while parameterizing credentials via `psql` variables). **PASS**.
3. **Open Feature Spec Synchronization**: `specs/017-day1-prod-profile/spec.md` was updated in lockstep with the 14-day backup retention default before finalizing this plan. All future surgical changes will be synced in the same branch before merge/distill. **PASS**.
4. **No Unjustified Complexity**: Reuses existing `scripts/compact_lancedb.py` and `docker/postgres/Dockerfile` rather than duplicating compaction logic or maintaining separate Postgres images. **PASS**.

*Post-Design Re-Check*: All Phase 1 artifacts (`research.md`, `data-model.md`, `contracts/`, `quickstart.md`) satisfy the Constitution gates with zero violations.

## Project Structure

### Documentation (this feature)

```text
specs/017-day1-prod-profile/
├── plan.md                                # This file
├── research.md                            # Phase 0 technical decisions & rationale
├── data-model.md                          # Profiles, role matrix, backup & allowlist entities
├── quickstart.md                          # Day-1 4 GB VPS deployment & restore runbook
├── contracts/
│   ├── day1-env-contract.md               # .env.prod.example & .env.cloud.example secret contracts
│   └── cli-and-jobs-contract.md           # Backup, restore, compaction, allowlist & retention CLIs
└── checklists/
    └── requirements.md                    # Spec quality checklist (16/16 passed)
```

### Source Code (repository root)

```text
config/
├── cdc_allowlist.example.txt              # NEW: Example explicit non-PHI table allowlist for Phase-2 CDC
└── postgres/
    ├── postgresql.conf                    # Existing local/Phase-2 CDC config
    ├── postgresql.prod.conf               # NEW: Day-1 4 GB VPS config (wal_level=replica, ssl=on, 128MB shared_buffers, max_connections=50)
    └── pg_hba.prod.conf                   # NEW: Enforces scram-sha-256 + hostssl, rejects hostnossl

docker/
├── backup/
│   └── Dockerfile                         # NEW: Pinned non-root image (pg_dump + age + gpg + awscli) for one-shot R2 backup/restore
├── compactor/
│   ├── Dockerfile                         # UPDATED: Pinned python:3.12.9-slim-bookworm, pinned requirements.txt, supercronic, non-root USER
│   └── requirements.txt                   # NEW: Exact pinned Python dependencies
├── minio-init/
│   └── Dockerfile                         # UPDATED: Pinned alpine:3.20.6 + non-root USER
└── postgres/
    ├── Dockerfile                         # Existing pinned apache/age:release_PG16_1.5.0 (runs as postgres UID 999)
    ├── init-context-engine.sh             # NEW: Env-parameterized wrapper replacing hardcoded passwords in SQL
    ├── init-context-engine.sql            # UPDATED: Uses psql variables (:'context_engine_rw_password', :'context_engine_ro_password')
    └── init-prod-roles.sh                 # NEW: Idempotent least-privilege role bootstrap (migrator, api_app, agents_app)

scripts/
├── apply_telemetry_pipeline.sh            # NEW: Env-parameterized runner for sql/01_telemetry_streaming_pipeline.sql
├── backup_postgres.sh                     # NEW: Encrypted pg_dump | age/gpg -> Cloudflare R2 kubo-backups (14-day retention)
├── check_security_invariants.sh           # NEW: Static policy guard (no :latest, no 0.0.0.0 in prod/cloud, no fallback secrets, non-root USER)
├── compact_lakekeeper.py                  # UPDATED: Honor RETENTION_DAYS (now(UTC) - timedelta(days=RETENTION_DAYS))
├── compact_lancedb.py                     # Existing (invoked by daily one-shot job in Day-1 prod)
├── init_pipeline.sh                       # UPDATED: Uses explicit non-PHI allowlist instead of --schema all by default
├── manage_pipeline.py                     # UPDATED: Strict SQL identifier validation + explicit non-PHI allowlist (--allowlist / --allowlist-file)
├── run_lancedb_compaction_job.sh          # NEW: One-shot Day-1 R2 LanceDB compaction wrapper (enforces HTTPS + bucket isolation)
├── sync_prod_roles.sh                     # NEW: Idempotent role/password sync helper for existing prod volumes
├── test_prod_profile.sh                   # NEW: Integration verification for Day-1 prod profile (TLS, roles, wal_level, memory, backup/restore)
└── verify_restore.sh                      # NEW: Downloads, verifies SHA-256, decrypts, restores & validates R2 backup

sql/
└── 01_telemetry_streaming_pipeline.sql    # UPDATED: Parameterized credentials & endpoints via psql variables

.github/workflows/
├── lancedb-compaction.yml                 # NEW: Daily scheduled + manual one-shot LanceDB compaction against Cloudflare R2
├── security-lint.yml                      # NEW: Compose validation, shellcheck, ruff, bandit, hadolint, gitleaks, security invariants, unit tests
├── test.yml                               # Existing local E2E test workflow
└── verify-restore.yml                     # NEW: Manual/scheduled encrypted R2 backup restore verification workflow

tests/
├── test_compact_lakekeeper.py             # NEW: Unit tests for RETENTION_DAYS cutoff & validation
└── test_manage_pipeline.py                # NEW: Unit tests for SQL identifier validation & non-PHI allowlist enforcement

docker-compose.prod.yml                    # NEW: Day-1 minimal production profile (postgres <=512MB, internal network, ops one-shot jobs)
docker-compose.cloud.yml                   # UPDATED: Hardened Phase-2 deferred profile (fail-fast secrets, 127.0.0.1 ports, pinned RisingWave)
docker-compose.yml                         # UPDATED: Pinned image tags (no :latest), env-injected Context Engine passwords
.env.prod.example                          # NEW: Day-1 production env template (R2 kubo-backups, kubo-lancedb, TLS, service roles)
.env.cloud.example                         # UPDATED: Explicit Phase-2 secrets, CDC allowlist, OIDC/auth notes
Makefile                                   # UPDATED: prod targets (up-prod, down-prod, prod-backup, prod-verify-restore, prod-lancedb-compact, lint)
README.md                                  # UPDATED: Day-1 VPS guide, restore runbook, Phase-2 Lakekeeper OIDC + RisingWave auth prerequisites
```

**Structure Decision**: Extends the existing flat infrastructure repository layout (`config/`, `docker/`, `scripts/`, `sql/`, `.github/workflows/`) with a lightweight `tests/` directory for fast Python unit tests, avoiding unnecessary packaging overhead while keeping Day-1 production (`docker-compose.prod.yml`) cleanly separated from local dev (`docker-compose.yml`) and deferred Phase-2 cloud analytics (`docker-compose.cloud.yml`).

## Complexity Tracking

No Constitution violations — table not required.
