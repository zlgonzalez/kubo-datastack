# Research & Technical Decisions: Day-1 Production Profile & Phase-2 Analytics Hardening

**Feature**: `017-day1-prod-profile`  
**Date**: 2026-12-21  
**Spec**: [spec.md](./spec.md)

## 1. Day-1 PostgreSQL 16 Tuning, TLS, and Network Isolation (4 GB VPS)

- **Decision**: Create a dedicated `docker-compose.prod.yml` (Day-1 profile) paired with `config/postgres/postgresql.prod.conf` and `config/postgres/pg_hba.prod.conf`. Configure PostgreSQL 16 + Apache AGE with `deploy.resources.limits.memory: 512M`, `shared_buffers = 128MB`, `work_mem = 4MB`, `maintenance_work_mem = 64MB`, `effective_cache_size = 384MB`, `max_connections = 50`, `wal_level = replica`, `max_wal_senders = 2`, `max_replication_slots = 0`, `ssl = on`, `password_encryption = scram-sha-256`, and `pg_hba.prod.conf` using `hostssl all all 0.0.0.0/0 scram-sha-256` and `hostnossl all all 0.0.0.0/0 reject` (while keeping `local all all scram-sha-256` or peer/trust only for local container socket healthchecks via `pg_isready`). Attach PostgreSQL exclusively to an internal Docker network (`kubo_internal`, `external: false` or configurable named bridge with zero `ports:` published on the host).
- **Rationale**:
  - `wal_level = replica` with `max_replication_slots = 0` eliminates logical WAL overhead and prevents orphaned replication slots from filling the VPS disk during Day 1.
  - Keeping `ports:` completely omitted in `docker-compose.prod.yml` guarantees PostgreSQL is unreachable from the public internet (`0.0.0.0`) while remaining directly addressable by sibling containers (`elderly-microservices`, `kubo-agents`, backup/migration one-shot containers) on the shared internal Docker network (`kubo_internal`).
  - `hostssl` + `hostnossl ... reject` + `scram-sha-256` enforces encryption in transit and strong password hashing even inside the Docker bridge network.
- **Alternatives Considered**:
  - Binding PostgreSQL to `127.0.0.1:5432` on the host: rejected for Day-1 because sibling containers communicate over the Docker network and don't need host port publication at all (loopback binding is used in Phase-2 cloud profile where host CLI tools may tunnel via SSH).
  - Reusing `config/postgres/postgresql.conf` with CLI flags: rejected because `postgresql.conf` enables `wal_level = logical` and 10 replication slots for local/Phase-2 CDC; a dedicated `postgresql.prod.conf` makes Day-1 intent explicit and auditable.

## 2. Least-Privilege Role Bootstrap & Secret Injection

- **Decision**:
  - Add a shell-based PostgreSQL init script `docker/postgres/init-prod-roles.sh` (mounted into `/docker-entrypoint-initdb.d/05-init-prod-roles.sh` in Day-1 prod and runnable idempotently via `scripts/sync_prod_roles.sh` for password rotation on existing volumes) that provisions:
    - `migrator`: non-superuser role with `CREATEDB` omitted, owning application schemas/DDL in `oltp` (and `context_engine` migrations where needed).
    - `api_app`: non-superuser DML-only role (`CONNECT`, `USAGE`, `SELECT, INSERT, UPDATE, DELETE`, sequence `USAGE, SELECT`) on `oltp` for `elderly-microservices` (no `CREATE` on schemas, no DDL, no superuser).
    - `agents_app`: non-superuser scoped role for `kubo-agents` with least-privilege access to its designated schemas / read-only views as configured.
  - Refactor `docker/postgres/init-context-engine.sql` into a shell wrapper `docker/postgres/init-context-engine.sh` (or use `psql -v` variables with `:'var'` / `format('%L', ...)` quoting) that reads `CONTEXT_ENGINE_RW_PASSWORD` and `CONTEXT_ENGINE_RO_PASSWORD` from the environment:
    - In Day-1 production and Phase-2 cloud profiles, fail fast (`:?required`) if passwords are not explicitly provided.
    - In local development (`docker-compose.yml`), allow explicit local-only `.env.example` values passed through compose so `make test-age` continues working seamlessly without hardcoded passwords in SQL source files.
- **Rationale**: Plain `.sql` files in `/docker-entrypoint-initdb.d/` cannot read environment variables securely without `psql -v` variable injection from a `.sh` entrypoint script. Using `psql -v` with `format('CREATE ROLE ... LOGIN PASSWORD %L', :'pw')` avoids SQL injection and removes 100% of hardcoded passwords from tracked SQL files.
- **Alternatives Considered**:
  - Hardcoding passwords in `init-context-engine.sql` and altering them afterward: rejected because it leaves literal credentials in version control and creates a brief window with default passwords.

## 3. Automated Encrypted Nightly Backups & Restore Verification (Cloudflare R2)

- **Decision**:
  - Provide `scripts/backup_postgres.sh` (runnable inside a lightweight pinned backup image `docker/backup/Dockerfile` or as a one-shot `docker compose -f docker-compose.prod.yml --profile ops run --rm backup` invoked by host cron/systemd timer, or via GitHub Actions).
  - Pipeline: `pg_dump --format=custom --compress=6` (or `--no-owner --no-privileges` / full cluster globals via `pg_dumpall --globals-only` + per-DB `pg_dump -Fc`) piped directly through `age` (preferred modern asymmetric/passphrase encryption using `BACKUP_AGE_RECIPIENT` public key — so the VPS never needs the decryption private key!) with optional `gpg` fallback (`BACKUP_ENCRYPTION_METHOD=age|gpg`), streamed to a temp file in a `0700` temp directory with a `trap` cleanup handler, then uploaded via AWS CLI v2 (`aws s3 cp --endpoint-url "$BACKUP_R2_ENDPOINT"`) to `s3://${BACKUP_R2_BUCKET:-kubo-backups}/postgres/YYYY-MM-DD/backup-<timestamp>.dump.age` with SHA-256 sidecar checksum.
  - Retention: Prune objects in `s3://${BACKUP_R2_BUCKET:-kubo-backups}/postgres/` older than `BACKUP_RETENTION_DAYS` (default `14`) after confirming the current upload succeeded.
  - Provide `scripts/verify_restore.sh` (and a scheduled/manual GitHub Actions workflow `.github/workflows/verify-restore.yml` or local/VPS runbook) that downloads the latest (or specified) `.age`/`.gpg` archive from R2, verifies its SHA-256 checksum, decrypts it using the operator's decryption key, restores it into an isolated ephemeral PostgreSQL 16 container (or temporary database), runs integrity checks (schema presence, table count, non-empty row counts / `pg_restore --list`), and tears down the temporary target.
- **Rationale**: Using `age` asymmetric public-key encryption (`age -r "$BACKUP_AGE_RECIPIENT"`) means the production VPS only stores the **public key** — even if the VPS is compromised, an attacker cannot decrypt historical backups stored in Cloudflare R2. Streaming with `trap` cleanup prevents disk exhaustion on a 4 GB VPS.
- **Alternatives Considered**:
  - Symmetric GPG passphrase only: acceptable as a secondary option, but asymmetric `age` is strictly safer on a single VPS because the decryption key stays offline/in a secrets manager.
  - Always-on backup sidecar container with cron: rejected to preserve RAM on the 4 GB VPS; host cron or systemd timer invoking a one-shot container uses 0 MB idle RAM.

## 4. Production LanceDB on Cloudflare R2 with Daily One-Shot Compaction

- **Decision**:
  - Configure `kubo-agents` LanceDB production contract in `.env.prod.example` targeting `LANCEDB_BUCKET=kubo-lancedb`, `LANCEDB_ALLOW_HTTP=false`, `S3_REGION=auto`, `S3_ENDPOINT=https://<account_id>.r2.cloudflarestorage.com`, `S3_PATH_STYLE_ACCESS=true` (or R2 compatible), `LANCEDB_RETENTION_DAYS=7`, and bucket isolation (`LANCEDB_BUCKET != BACKUP_R2_BUCKET` and `LANCEDB_BUCKET != S3_BUCKET`).
  - Provide a one-shot compaction command (`scripts/run_lancedb_compaction_job.sh` + `docker-compose.prod.yml` `ops` profile service `lancedb-compactor` with `restart: "no"` overriding entrypoint to run `python3 /scripts/compact_lancedb.py` and exit) plus a scheduled GitHub Actions workflow (`.github/workflows/lancedb-compaction.yml`, daily cron + `workflow_dispatch`) and host cron/systemd timer example so operators can run daily compaction either via GitHub Actions or VPS host cron with **0 MB idle VPS memory**.
- **Rationale**: Reuses the existing, battle-tested `scripts/compact_lancedb.py` without running the 512 MB `compactor` cron daemon 24/7 on the 4 GB VPS.
- **Alternatives Considered**:
  - Running `compactor` container continuously with a lower memory limit: rejected because LanceDB compaction needs burst memory during fragment rewrite and an idle cron container still wastes RAM and attack surface.

## 5. Phase-2 Deferred Cloud Analytics Hardening

- **Decision**:
  1. **Mandatory Secrets (`docker-compose.cloud.yml`)**: Replace `${LAKEKEEPER_ENCRYPTION_KEY:-ThisIsA32ByteLongEncryptionKey123!}` with `${LAKEKEEPER_ENCRYPTION_KEY:?LAKEKEEPER_ENCRYPTION_KEY is required}`, and require `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `S3_BUCKET`, `LANCEDB_BUCKET`, `CONTEXT_ENGINE_RW_PASSWORD`, `CONTEXT_ENGINE_RO_PASSWORD` with `:?required` syntax.
  2. **Loopback-Only Port Bindings (`docker-compose.cloud.yml`)**: Bind `127.0.0.1:${POSTGRES_PORT:-5432}:5432`, `127.0.0.1:${LAKEKEEPER_PORT:-8181}:8181`, `127.0.0.1:${RISINGWAVE_PORT:-4566}:4566`, and `127.0.0.1:${RISINGWAVE_DASHBOARD_PORT:-5691}:5691`. Document Phase-2 activation prerequisites for Lakekeeper OIDC (`LAKEKEEPER__OPENID_PROVIDER_URI`, `LAKEKEEPER__OPENID_AUDIENCE`, authorization backend) and RisingWave authentication (`CREATE USER` / password auth + TLS) before exposing any endpoint beyond loopback/VPN.
  3. **Parameterized Telemetry SQL (`sql/01_telemetry_streaming_pipeline.sql`)**: Replace hardcoded `'postgres'`, `'minioadmin'`, `'http://minio:9000'`, `'http://lakekeeper:8181/catalog'` with `psql` variables (`:'pg_user'`, `:'pg_password'`, `:'pg_db'`, `:'lakekeeper_uri'`, `:'lakekeeper_warehouse'`, `:'s3_endpoint'`, `:'aws_access_key_id'`, `:'aws_secret_access_key'`, `:'s3_region'`, `:'s3_path_style_access'`) and provide a helper wrapper `scripts/apply_telemetry_pipeline.sh` that injects them from environment variables (failing fast if missing in non-local mode).
  4. **Identifier Validation & Non-PHI CDC Allowlist (`scripts/manage_pipeline.py` & `scripts/init_pipeline.sh`)**:
     - Add strict PostgreSQL identifier validation (`^[a-zA-Z_][a-zA-Z0-9_]{0,62}$`) for all `schema`, `table`, and `column` inputs before interpolating into SQL, preventing SQL injection.
     - Replace `--schema all` as the default in `init_pipeline.sh` and `manage_pipeline.py sync-all` with an explicit non-PHI table allowlist (`--allowlist` CLI flag or `CDC_TABLE_ALLOWLIST` env var / `config/cdc_allowlist.txt` containing comma/newline-separated `schema.table` entries). Require `--allow-all-schemas` (explicit opt-in for local dev/tests only) if someone wants legacy `--schema all` behavior, and reject `--schema all` in cloud/prod mode.
  5. **Honor `RETENTION_DAYS` in `scripts/compact_lakekeeper.py`**:
     - Parse `RETENTION_DAYS` from env (default `7`, overrideable via `--retention-days`), validate integer `>= 0` (reject negative/non-integer with exit code 2), compute `cutoff = datetime.now(timezone.utc) - timedelta(days=retention_days)`, and call `tbl.maintenance.expire_snapshots().older_than(cutoff).commit()`. Only flag `needs_expire = True` when at least one non-current snapshot has `timestamp_ms < int(cutoff.timestamp() * 1000)`.
- **Rationale**: Eliminates all high-severity security and compliance risks (hardcoded secrets, public admin UIs, accidental PHI replication, SQL injection, premature time-travel loss) while preserving local E2E test compatibility.

## 6. Container Hardening, Dependency Pinning, and CI Security/Lint Gates

- **Decision**:
  - **Pin all container images**:
    - RisingWave: replace `risingwavelabs/risingwave:latest` in `docker-compose.cloud.yml` and `docker-compose.yml` with pinned version `${RISINGWAVE_VERSION:-v2.2.2}` (or verified current stable release tag).
    - MinIO (local dev): replace `cgr.dev/chainguard/minio:latest` with a pinned tag/digest or official pinned release tag (e.g., `minio/minio:RELEASE.2025-04-22T22-12-26Z`).
    - Python compactor base: pin `python:3.12.9-slim-bookworm` (instead of floating `python:3.12-slim`).
    - Alpine init/backup base: pin `alpine:3.20.6` (instead of `alpine:3.20`).
    - PostgreSQL + AGE base: already pinned `apache/age:release_PG16_1.5.0`.
  - **Pin Python dependencies**: Create `docker/compactor/requirements.txt` with exact pinned versions (`pyiceberg==...`, `pyarrow==...`, `duckdb==...`, `lancedb==...`, `boto3==...`) and install via `pip install --no-cache-dir -r requirements.txt`.
  - **Non-root `USER` directives**:
    - `docker/minio-init/Dockerfile`: create non-root user (`adduser -D -u 10001 appuser`), `USER 10001`.
    - `docker/backup/Dockerfile`: create non-root user (`10001`), `USER 10001`.
    - `docker/compactor/Dockerfile`: create non-root user `compactor` (UID `10001`); replace root `cron` daemon with `supercronic` (pinned release binary with SHA-256 check) so scheduled compaction runs cleanly as non-root `USER compactor` with `/tmp/compactor.env` (`0600`) and stdout logging — and supports direct one-shot execution (`python3 /scripts/compact_lancedb.py`) as non-root!
    - `docker/postgres/Dockerfile`: runs PostgreSQL as the standard `postgres` user (UID 999); verify no root runtime processes remain after entrypoint handoff.
  - **CI Security & Lint Workflow (`.github/workflows/security-lint.yml`)**:
    - Run on every PR and push to `main`:
      - `docker compose config` validation across `docker-compose.yml`, `docker-compose.prod.yml` (with dummy secrets), and `docker-compose.cloud.yml` (verifying both fail-fast when secrets are missing and valid config when provided).
      - `shellcheck` across all `scripts/*.sh` and `docker/**/*.sh`.
      - `ruff` (lint + format check) and `bandit` (security static analysis) across `scripts/*.py`.
      - `hadolint` across all `docker/*/Dockerfile`.
      - Secret scanning (`gitleaks`) + custom policy script (`scripts/check_security_invariants.sh`) asserting: zero `:latest` tags in compose/Dockerfiles, zero `0.0.0.0` host port bindings in prod/cloud compose, zero hardcoded fallback keys/passwords, pinned Python requirements, and non-root `USER` in custom Dockerfiles.
- **Rationale**: `supercronic` is the industry standard for running cron jobs inside non-root containers without needing setuid/root `cron` daemons, making the compactor container both simpler and strictly non-root.
