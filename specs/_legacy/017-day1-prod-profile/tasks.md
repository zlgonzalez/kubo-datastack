# Tasks: Day-1 Cost-Optimized Production Profile & Phase-2 Analytics Hardening

**Input**: Design documents from `/specs/017-day1-prod-profile/`  
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/day1-env-contract.md`, `contracts/cli-and-jobs-contract.md`, `quickstart.md`

**Tests**: Unit and integration verification tasks are included where explicitly required by the specification and plan (Day-1 profile verification, restore verification, identifier/allowlist & `RETENTION_DAYS` unit tests, and CI security/lint gates).

**Organization**: Tasks are grouped by user story in priority order (`US1` P1 → `US2` P1 → `US3` P2 → `US4` P2 → `US5` P3) so each story is independently implementable and testable.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story label (`[US1]`–`[US5]`) for user story phases only
- Every task includes exact repository file paths

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Create directory scaffolding and baseline environment templates shared across profiles

- [X] T001 Create new directories `docker/backup/` and `tests/` for the one-shot backup image and Python unit test suite
- [X] T002 [P] Create Day-1 production environment template with fail-fast secret placeholders, TLS cert path, Cloudflare R2 `kubo-backups` and `kubo-lancedb` contracts in `.env.prod.example`
- [X] T003 [P] Create example explicit non-PHI CDC table allowlist file with documentation comments in `config/cdc_allowlist.example.txt`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Eliminate hardcoded SQL role passwords in Context Engine initialization so all profiles (Day-1 prod, Phase-2 cloud, local dev) inject credentials exclusively from environment variables

**⚠️ CRITICAL**: Complete before User Story 1, User Story 4, and User Story 5

- [X] T004 Refactor `docker/postgres/init-context-engine.sql` to remove literal `'context_engine_rw'` and `'context_engine_ro'` passwords and accept `psql` variables (`:'context_engine_rw_password'`, `:'context_engine_ro_password'`) via safe `format('%L', ...)` quoting
- [X] T005 Create idempotent environment-driven wrapper script `docker/postgres/init-context-engine.sh` that validates `CONTEXT_ENGINE_RW_PASSWORD` and `CONTEXT_ENGINE_RO_PASSWORD` (failing fast when unset/empty) and invokes `psql -v` against `docker/postgres/init-context-engine.sql`
- [X] T006 Update local `docker-compose.yml` and `.env.example` to mount `docker/postgres/init-context-engine.sh` and pass explicit local dev `CONTEXT_ENGINE_RW_PASSWORD` and `CONTEXT_ENGINE_RO_PASSWORD` env vars so `make test-age` remains green without hardcoded SQL passwords

**Checkpoint**: Zero hardcoded passwords remain in `docker/postgres/init-context-engine.sql`; local Context Engine initialization works via env injection.

---

## Phase 3: User Story 1 - Deploy Minimal, Hardened Day-1 Production Database on a 4 GB VPS (Priority: P1) 🎯 MVP

**Goal**: Provide a minimal, memory-bounded (≤512 MB), TLS-only, internal-network-only PostgreSQL 16 + Apache AGE Day-1 production profile with `wal_level=replica` and least-privilege `migrator`, `api_app`, and `agents_app` roles.

**Independent Test**: Start `docker-compose.prod.yml` with explicit secrets and test TLS certificates; verify memory limit is ≤512 MB, zero `0.0.0.0` host port bindings exist, `wal_level=replica` and `max_replication_slots=0`, plaintext connections are rejected while TLS connections succeed for `migrator`, `api_app`, and `agents_app` under their least-privilege boundaries, and missing secrets fail fast.

### Implementation for User Story 1

- [X] T007 [P] [US1] Create Day-1 PostgreSQL 16 VPS configuration (`wal_level = replica`, `max_replication_slots = 0`, `max_wal_senders = 2`, `shared_buffers = 128MB`, `work_mem = 4MB`, `maintenance_work_mem = 64MB`, `effective_cache_size = 384MB`, `max_connections = 50`, `ssl = on`, `password_encryption = scram-sha-256`) in `config/postgres/postgresql.prod.conf`
- [X] T008 [P] [US1] Create strict TLS + SCRAM authentication policy (`hostssl all all 0.0.0.0/0 scram-sha-256`, `hostnossl all all 0.0.0.0/0 reject`) in `config/postgres/pg_hba.prod.conf`
- [X] T009 [P] [US1] Create idempotent least-privilege role bootstrap script provisioning non-superuser `migrator`, `api_app`, and `agents_app` roles from fail-fast env vars (`POSTGRES_MIGRATOR_PASSWORD`, `POSTGRES_API_APP_PASSWORD`, `POSTGRES_AGENTS_APP_PASSWORD`) in `docker/postgres/init-prod-roles.sh`
- [X] T010 [P] [US1] Create idempotent role/password synchronization helper for existing production volumes in `scripts/sync_prod_roles.sh`
- [X] T011 [US1] Create Day-1 minimal production Compose profile (`postgres` capped at `512M` RAM, zero `ports:`, internal `kubo_internal` network, read-only TLS cert mount, fail-fast `${VAR:?required}` secrets, omitting RisingWave/Lakekeeper/MinIO/always-on compactor) in `docker-compose.prod.yml` (depends on T007, T008, T009)
- [X] T012 [US1] Create Day-1 production profile integration verification script testing fail-fast missing secrets, ≤512 MB limit, zero host ports, `wal_level=replica`, TLS rejection/acceptance, and least-privilege role boundaries in `scripts/test_prod_profile.sh` (depends on T011)

**Checkpoint**: User Story 1 (MVP) is fully functional and independently verifiable via `scripts/test_prod_profile.sh`.

---

## Phase 4: User Story 2 - Automated Encrypted Nightly Backups & Verified Restore to Cloudflare R2 (Priority: P1)

**Goal**: Automate client-side encrypted (`age` or `gpg`) nightly PostgreSQL backups to Cloudflare R2 (`kubo-backups`) with 14-day retention pruning, plus a repeatable restore verification script and GitHub Actions workflow.

**Independent Test**: Run the one-shot backup job against a populated Day-1 PostgreSQL instance targeting an S3/R2-compatible bucket; verify uploaded `.dump.age` is unreadable without the decryption key, SHA-256 sidecar matches, expired objects older than 14 days are pruned, temp files are cleaned up, and `scripts/verify_restore.sh` decrypts and restores cleanly into an isolated verification database.

### Implementation for User Story 2

- [X] T013 [P] [US2] Create pinned, non-root (`USER 10001`) one-shot backup/restore container image with `postgresql16-client`, `age`, `gnupg`, `aws-cli`, and `bash` in `docker/backup/Dockerfile`
- [X] T014 [P] [US2] Create encrypted nightly backup script (`pg_dump --format=custom` piped to `age`/`gpg`, `PGSSLMODE=require`, `0700` temp dir with `trap` cleanup, HTTPS R2 enforcement, bucket isolation check, `.sha256` sidecar upload, 14-day retention pruning after successful upload) in `scripts/backup_postgres.sh`
- [X] T015 [P] [US2] Create restore verification script (downloads latest or `--backup-key` archive + `.sha256`, verifies checksum, decrypts via `age`/`gpg`, restores into isolated verification DB, validates schemas/row counts, cleans up) in `scripts/verify_restore.sh`
- [X] T016 [US2] Add one-shot `backup` service (`profiles: ["ops"]`, `restart: "no"`, `kubo_internal` network, fail-fast `BACKUP_R2_*` and encryption vars) to `docker-compose.prod.yml` (depends on T013, T014)
- [X] T017 [US2] Create manual/scheduled GitHub Actions restore verification workflow invoking `scripts/verify_restore.sh` in `.github/workflows/verify-restore.yml` (depends on T015)

**Checkpoint**: User Stories 1 and 2 work independently; Day-1 PostgreSQL has verified encrypted off-host R2 backups and repeatable restore testing.

---

## Phase 5: User Story 3 - Production LanceDB on Cloudflare R2 with Scheduled Daily Compaction (Priority: P2)

**Goal**: Configure `kubo-agents` LanceDB to use Cloudflare R2 (`kubo-lancedb`, HTTPS-only) and run LanceDB compaction as a daily one-shot job (0 MB idle VPS memory) instead of an always-on 512 MB container.

**Independent Test**: Run `scripts/run_lancedb_compaction_job.sh` or `docker compose -f docker-compose.prod.yml --profile ops run --rm lancedb-compactor` against R2/S3 with `LANCEDB_ALLOW_HTTP=false`; verify it enforces bucket isolation (`LANCEDB_BUCKET != BACKUP_R2_BUCKET` and `S3_BUCKET`), compacts fragments, prunes old versions, and exits with code 0 leaving zero resident containers.

### Implementation for User Story 3

- [X] T018 [P] [US3] Create one-shot production LanceDB compaction wrapper enforcing `LANCEDB_ALLOW_HTTP=false`, HTTPS `S3_ENDPOINT`, and bucket isolation before invoking `scripts/compact_lancedb.py` in `scripts/run_lancedb_compaction_job.sh`
- [X] T019 [US3] Add one-shot `lancedb-compactor` service (`profiles: ["ops"]`, `restart: "no"`, entrypoint executing `/scripts/run_lancedb_compaction_job.sh`, `LANCEDB_ALLOW_HTTP=false`) to `docker-compose.prod.yml` (depends on T018)
- [X] T020 [P] [US3] Create scheduled daily (`0 3 * * *` UTC) and `workflow_dispatch` GitHub Actions workflow running pinned `scripts/compact_lancedb.py` against Cloudflare R2 `kubo-lancedb` in `.github/workflows/lancedb-compaction.yml`

**Checkpoint**: Production `kubo-agents` LanceDB runs against Cloudflare R2 with daily one-shot compaction and 0 MB idle VPS memory overhead.

---

## Phase 6: User Story 4 - Harden Deferred Phase-2 Cloud Analytics Profile Against Insecure Launch (Priority: P2)

**Goal**: Eliminate all insecure defaults, hardcoded encryption keys/credentials, public `0.0.0.0` ports, SQL injection / `--schema all` PHI exposure, and ignored `RETENTION_DAYS` in the deferred Phase-2 cloud analytics stack.

**Independent Test**: Validate `docker-compose.cloud.yml` fails fast when `LAKEKEEPER_ENCRYPTION_KEY` or DB/R2 secrets are unset; confirm ports `5432`, `8181`, `4566`, `5691` bind only to `127.0.0.1`; verify `sql/01_telemetry_streaming_pipeline.sql` contains zero hardcoded credentials; run unit tests in `tests/test_manage_pipeline.py` and `tests/test_compact_lakekeeper.py` confirming strict identifier validation, explicit non-PHI allowlist enforcement, and `RETENTION_DAYS` snapshot retention.

### Tests for User Story 4

- [X] T021 [P] [US4] Write unit tests for strict PostgreSQL identifier validation (rejecting SQL injection/invalid names) and explicit non-PHI allowlist enforcement (`--allowlist`, `--allowlist-file`, rejecting default `--schema all` in prod/cloud) in `tests/test_manage_pipeline.py`
- [X] T022 [P] [US4] Write unit tests for `RETENTION_DAYS` parsing, invalid-value rejection (exit code 2), cutoff calculation (`now(UTC) - timedelta(days=RETENTION_DAYS)`), and snapshot expiration filtering in `tests/test_compact_lakekeeper.py`

### Implementation for User Story 4

- [X] T023 [P] [US4] Harden `docker-compose.cloud.yml`: replace `${LAKEKEEPER_ENCRYPTION_KEY:-ThisIsA32ByteLongEncryptionKey123!}` with `${LAKEKEEPER_ENCRYPTION_KEY:?required}`, enforce `:?required` on all DB/Context Engine/S3 secrets, bind `5432`, `8181`, `4566`, `5691` to `127.0.0.1`, mount `docker/postgres/init-context-engine.sh`, and pin RisingWave image tag `${RISINGWAVE_VERSION:-v2.2.2}`
- [X] T024 [P] [US4] Update `.env.cloud.example` to remove insecure placeholder defaults where appropriate, document mandatory `LAKEKEEPER_ENCRYPTION_KEY`, `CONTEXT_ENGINE_*_PASSWORD`, `CDC_TABLE_ALLOWLIST`, `RISINGWAVE_VERSION`, and document Lakekeeper OIDC + RisingWave auth prerequisites
- [X] T025 [P] [US4] Parameterize all database and S3 credentials/endpoints out of `sql/01_telemetry_streaming_pipeline.sql` using `psql` variables (`:'pg_user'`, `:'pg_password'`, `:'pg_db'`, `:'lakekeeper_uri'`, `:'lakekeeper_warehouse'`, `:'s3_endpoint'`, `:'aws_access_key_id'`, `:'aws_secret_access_key'`, `:'s3_region'`, `:'s3_path_style_access'`)
- [X] T026 [US4] Create environment-parameterized wrapper script `scripts/apply_telemetry_pipeline.sh` that validates required variables and applies `sql/01_telemetry_streaming_pipeline.sql` via `psql -v` (depends on T025)
- [X] T027 [US4] Update `scripts/manage_pipeline.py` to add strict identifier validation (`^[a-zA-Z_][a-zA-Z0-9_]{0,62}$`) across all SQL-interpolated schema/table/column names and replace `--schema all` default in `sync-all` with explicit non-PHI allowlist (`--allowlist`, `--allowlist-file`, `CDC_TABLE_ALLOWLIST`, `CDC_ALLOWLIST_FILE`, requiring explicit `--allow-all-schemas` only in local dev)
- [X] T028 [US4] Update `scripts/init_pipeline.sh` to sync via explicit non-PHI allowlist by default and only pass `--allow-all-schemas` when `KUBO_ENV=local` (preserving local E2E test compatibility) (depends on T027)
- [X] T029 [US4] Update `scripts/compact_lakekeeper.py` to read and validate `RETENTION_DAYS` (and `--retention-days`), compute `now(UTC) - timedelta(days=retention_days)`, and only expire snapshots older than the cutoff while preserving snapshots within the retention window

**Checkpoint**: Deferred Phase-2 analytics cannot be launched insecurely; all unit tests in `tests/test_manage_pipeline.py` and `tests/test_compact_lakekeeper.py` pass.

---

## Phase 7: User Story 5 - Harden Custom Containers, Pin Dependencies, and Enforce CI Security/Lint Gates (Priority: P3)

**Goal**: Run all custom containers as non-root users, pin all base/service image tags and Python dependencies, and enforce automated security, secret-scanning, and lint checks in CI.

**Independent Test**: Build all custom Dockerfiles and verify runtime `id -u` is non-zero; run `scripts/check_security_invariants.sh` and the checks in `.github/workflows/security-lint.yml` (`docker compose config`, `shellcheck`, `ruff`, `bandit`, `hadolint`, `pytest`) and confirm all pass with exit code 0.

### Implementation for User Story 5

- [X] T030 [P] [US5] Create exact pinned Python dependency manifest (`pyiceberg`, `pyarrow`, `duckdb`, `lancedb`, `boto3`) in `docker/compactor/requirements.txt`
- [X] T031 [US5] Harden `docker/compactor/Dockerfile`: pin `python:3.12.9-slim-bookworm`, install from `docker/compactor/requirements.txt`, replace root `cron` with pinned `supercronic` (with SHA-256 verification), create non-root user `compactor` (`UID 10001`), store `0600` env file in a non-root-writable path, and set `USER compactor` (depends on T030)
- [X] T032 [P] [US5] Harden `docker/minio-init/Dockerfile`: pin `alpine:3.20.6`, create non-root user (`UID 10001`), and add `USER 10001`
- [X] T033 [P] [US5] Pin remaining floating `:latest` image tags (`risingwavelabs/risingwave:${RISINGWAVE_VERSION:-v2.2.2}` and pinned MinIO release tag) in `docker-compose.yml`
- [X] T034 [P] [US5] Create static security invariants verification script checking zero `:latest` tags, zero `0.0.0.0` ports in prod/cloud compose, zero hardcoded fallback keys/passwords, pinned Python requirements, and non-root `USER` in custom Dockerfiles in `scripts/check_security_invariants.sh`
- [X] T035 [US5] Create CI security & lint GitHub Actions workflow running Compose config validation (including fail-fast missing-secret tests), `shellcheck`, `ruff`, `bandit`, `hadolint`, `gitleaks`, `scripts/check_security_invariants.sh`, and `pytest tests/` in `.github/workflows/security-lint.yml` (depends on T031, T032, T033, T034)

**Checkpoint**: All custom containers run as non-root with pinned versions; CI security/lint gates catch regressions automatically.

---

## Phase 8: Polish & Cross-Cutting Concerns

**Purpose**: Wire operational ergonomics, documentation, and final end-to-end verification

- [X] T036 [P] Add Day-1 production, backup/restore, one-shot LanceDB compaction, and lint targets (`up-prod`, `down-prod`, `prod-backup`, `prod-verify-restore`, `prod-lancedb-compact`, `test-prod`, `lint-security`) to `Makefile`
- [X] T037 [P] Update `README.md` with Day-1 4 GB VPS deployment guide, Cloudflare R2 backup & restore verification runbook, daily one-shot LanceDB compaction setup, and Phase-2 Lakekeeper OIDC + RisingWave authentication prerequisites
- [X] T038 Update `scripts/run_compaction.sh` if needed for non-root compactor `/tmp/compactor.env` compatibility and verify `scripts/check_security_invariants.sh`, `pytest tests/`, `shellcheck`, and `docker compose config` pass across all three compose profiles (`docker-compose.yml`, `docker-compose.prod.yml`, `docker-compose.cloud.yml`)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: No dependencies — start immediately.
- **Phase 2 (Foundational)**: Depends on Phase 1 — **blocks** US1, US4, and US5 (removes hardcoded Context Engine SQL passwords used across all profiles).
- **Phase 3 (US1 - P1 MVP)**: Depends on Phase 2.
- **Phase 4 (US2 - P1)**: Depends on Phase 3 (`docker-compose.prod.yml` base for adding the `backup` one-shot service), though `docker/backup/Dockerfile`, `scripts/backup_postgres.sh`, and `scripts/verify_restore.sh` can be authored in parallel with US1.
- **Phase 5 (US3 - P2)**: Depends on Phase 3 (`docker-compose.prod.yml` for adding `lancedb-compactor`), while `scripts/run_lancedb_compaction_job.sh` and `.github/workflows/lancedb-compaction.yml` can be authored in parallel.
- **Phase 6 (US4 - P2)**: Depends on Phase 2 — completely independent of US1/US2/US3.
- **Phase 7 (US5 - P3)**: Depends on Phase 2 and Phase 6 (for complete security invariant coverage across all Dockerfiles and compose files).
- **Phase 8 (Polish)**: Depends on all user stories completing.

### Parallel Opportunities

- **Within Phase 1**: `T002` (`.env.prod.example`) and `T003` (`config/cdc_allowlist.example.txt`) run in parallel.
- **Within Phase 3 (US1)**: `T007` (`postgresql.prod.conf`), `T008` (`pg_hba.prod.conf`), `T009` (`init-prod-roles.sh`), and `T010` (`sync_prod_roles.sh`) all touch distinct files and run in parallel.
- **Within Phase 4 (US2)**: `T013` (`docker/backup/Dockerfile`), `T014` (`backup_postgres.sh`), and `T015` (`verify_restore.sh`) run in parallel.
- **Within Phase 6 (US4)**: `T021`, `T022`, `T023`, `T024`, and `T025` all touch distinct files and run in parallel.
- **Within Phase 7 (US5)**: `T030`, `T032`, `T033`, and `T034` run in parallel.

### Suggested MVP Scope

- **MVP = Phase 1 + Phase 2 + Phase 3 (US1) + Phase 4 (US2)** (17 tasks: `T001`–`T017`): Delivers the complete, TLS-hardened, ≤512 MB Day-1 PostgreSQL production profile on a 4 GB VPS with encrypted nightly Cloudflare R2 backups and verified restore.
- **Incremental Next**: Phase 5 (US3: R2 `kubo-lancedb` + daily compaction) → Phase 6 (US4: Phase-2 cloud analytics hardening) → Phase 7 (US5: container non-root/pinning + CI security/lint) → Phase 8 (Polish).

---

## Requirements-to-Tasks Traceability Matrix

| Requirement | User Story | Implementing & Verification Tasks |
|---|---|---|
| `FR-001` (Day-1 Minimal Production Profile) | US1 | `T002`, `T011`, `T012`, `T036` |
| `FR-002` (PostgreSQL Memory & VPS Tuning ≤512 MB) | US1 | `T007`, `T011`, `T012` |
| `FR-003` (Internal-Only Network Binding) | US1 | `T011`, `T012`, `T034` |
| `FR-004` (Mandatory TLS for PostgreSQL) | US1 | `T007`, `T008`, `T011`, `T012` |
| `FR-005` (Least-Privilege Service Roles: `migrator`, `api_app`, `agents_app`) | US1 | `T004`, `T005`, `T009`, `T010`, `T011`, `T012` |
| `FR-006` (Disable Logical Replication & `REPLICA IDENTITY FULL` in Day-1) | US1 | `T007`, `T011`, `T012` |
| `FR-007` (Automated Encrypted Nightly Backups to Cloudflare R2 `kubo-backups`) | US2 | `T001`, `T002`, `T013`, `T014`, `T016`, `T036` |
| `FR-008` (Documented Restore Verification) | US2 | `T015`, `T017`, `T036`, `T037` |
| `FR-009` (Production Cloudflare R2 Contract for `kubo-agents` LanceDB) | US3 | `T002`, `T018`, `T019`, `T037` |
| `FR-010` (Scheduled Daily One-Shot LanceDB Compaction) | US3 | `T018`, `T019`, `T020`, `T036` |
| `FR-011` (Eliminate Hardcoded Fallback Secrets) | US4 | `T004`, `T005`, `T006`, `T023`, `T024`, `T025`, `T026`, `T034` |
| `FR-012` (Require Explicit Environment Secrets) | US4 | `T005`, `T009`, `T011`, `T023`, `T024`, `T035` |
| `FR-013` (Private/Loopback-Only Port Bindings in Phase-2 Cloud Profile) | US4 | `T023`, `T024`, `T034`, `T037` |
| `FR-014` (Explicit Non-PHI CDC Table Allowlist & Identifier Validation) | US4 | `T003`, `T021`, `T024`, `T027`, `T028` |
| `FR-015` (Honor `RETENTION_DAYS` in Iceberg Snapshot Expiration) | US4 | `T022`, `T029` |
| `FR-016` (Non-Root Custom Containers) | US5 | `T013`, `T031`, `T032`, `T034`, `T038` |
| `FR-017` (Pinned Container Image Versions) | US5 | `T013`, `T023`, `T031`, `T032`, `T033`, `T034` |
| `FR-018` (Automated CI Security & Lint Gates) | US5 | `T034`, `T035`, `T036`, `T038` |
| `FR-019` (Backup Retention Pruning & Temp File Cleanup) | US2 | `T014`, `T016` |
| `FR-020` (Pinned Python Dependencies) | US5 | `T020`, `T030`, `T031`, `T034` |
