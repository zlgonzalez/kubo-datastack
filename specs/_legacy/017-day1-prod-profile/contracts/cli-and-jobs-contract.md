# Operational CLI, Scripts & Scheduled Jobs Contract

**Feature**: `017-day1-prod-profile`

## 1. Automated Encrypted Nightly Backup (`scripts/backup_postgres.sh`)

- **Invocation**:
  - One-shot container: `docker compose --env-file .env.prod -f docker-compose.prod.yml --profile ops run --rm backup`
  - Makefile target: `make prod-backup`
- **Behavior**:
  1. Validates required env vars (`POSTGRES_USER`, `POSTGRES_PASSWORD`, `BACKUP_R2_ENDPOINT`, `BACKUP_R2_BUCKET`, `BACKUP_R2_ACCESS_KEY_ID`, `BACKUP_R2_SECRET_ACCESS_KEY`, encryption key) and enforces `https://` on `BACKUP_R2_ENDPOINT` and bucket isolation (`BACKUP_R2_BUCKET != LANCEDB_BUCKET`).
  2. Connects to `postgres:5432` with `PGSSLMODE=require`.
  3. Streams `pg_dump --format=custom --compress=6` for each configured database (`oltp`, `context_engine`) directly into `age -r "$BACKUP_AGE_RECIPIENT"` (or `gpg --encrypt`) inside a `0700` temp dir with `trap 'rm -rf "$TMPDIR"' EXIT`.
  4. Computes `.sha256` checksum and uploads encrypted dump + checksum to `s3://${BACKUP_R2_BUCKET}/postgres/YYYY-MM-DD/`.
  5. Only after all uploads succeed, prunes objects under `postgres/` older than `BACKUP_RETENTION_DAYS` (default `14`).
- **Exit Codes**: `0` on success; `2` on invalid/missing configuration; `1` on dump/encryption/upload failure.

## 2. Restore Verification (`scripts/verify_restore.sh`)

- **Invocation**:
  - Host / CI: `./scripts/verify_restore.sh [--backup-key <s3-key>] [--db <dbname>]`
  - Makefile target: `make prod-verify-restore`
  - GitHub Actions: `.github/workflows/verify-restore.yml` (manual `workflow_dispatch` + optional weekly schedule)
- **Behavior**:
  1. Resolves latest `.dump.age` (or `.dump.gpg`) object under `s3://${BACKUP_R2_BUCKET}/postgres/` (or explicit `--backup-key`).
  2. Downloads encrypted archive and `.sha256` sidecar into `0700` temp dir with `trap` cleanup; verifies SHA-256 integrity.
  3. Decrypts archive using `BACKUP_AGE_IDENTITY_FILE` / `BACKUP_AGE_IDENTITY` (or GPG key).
  4. Restores into an isolated verification PostgreSQL 16 database (`pg_restore --clean --if-exists --exit-on-error`), verifies tables/schemas exist, prints table row counts, and tears down the verification database.
- **Exit Codes**: `0` on verified restore; non-zero on missing archive, checksum mismatch, decryption error, or restore error.

## 3. Daily One-Shot LanceDB Compaction (`scripts/run_lancedb_compaction_job.sh` & `.github/workflows/lancedb-compaction.yml`)

- **Invocation**:
  - One-shot VPS job: `docker compose --env-file .env.prod -f docker-compose.prod.yml --profile ops run --rm lancedb-compactor`
  - Makefile target: `make prod-lancedb-compact`
  - GitHub Actions: `.github/workflows/lancedb-compaction.yml` (daily `0 3 * * *` UTC + `workflow_dispatch`)
- **Behavior**:
  1. Validates `LANCEDB_ALLOW_HTTP=false`, `https://` `S3_ENDPOINT`, and `LANCEDB_BUCKET != BACKUP_R2_BUCKET` / `S3_BUCKET`.
  2. Executes `python3 /scripts/compact_lancedb.py` as non-root user (`UID 10001`).
  3. Exits cleanly immediately after compaction and version pruning (`LANCEDB_RETENTION_DAYS=7`), leaving 0 MB idle memory on the VPS.

## 4. Phase-2 CDC Pipeline Allowlist & Identifier Validation (`scripts/manage_pipeline.py`)

- **Identifier Validation**:
  - Every `schema` and `table` argument in `register-table`, `drop-table`, `list-tables`, `sync-all`, and `compact-table` MUST match `^[a-zA-Z_][a-zA-Z0-9_]{0,62}$` (otherwise exit code `2`).
- **`sync-all` Allowlist Contract**:
  - `--allowlist <schema.table,...>` or `--allowlist-file <path>` (default env: `CDC_TABLE_ALLOWLIST` or `CDC_ALLOWLIST_FILE=config/cdc_allowlist.txt`).
  - Default behavior requires an explicit non-PHI allowlist; `--schema all` is no longer the default and requires explicit `--allow-all-schemas` (blocked when `KUBO_ENV=prod` or `KUBO_ENV=cloud`).
  - `scripts/init_pipeline.sh` uses `CDC_TABLE_ALLOWLIST` / `CDC_ALLOWLIST_FILE` when set, and only allows `--allow-all-schemas` in explicit local dev mode (`KUBO_ENV=local`).

## 5. Phase-2 Iceberg Snapshot Retention (`scripts/compact_lakekeeper.py`)

- **CLI / Env Contract**:
  - Reads `RETENTION_DAYS` from environment (default `7`) or `--retention-days <int>`.
  - Validates `retention_days >= 0` integer (exit code `2` on invalid value).
  - Computes `cutoff = datetime.now(timezone.utc) - timedelta(days=retention_days)`.
  - Calls `tbl.maintenance.expire_snapshots().older_than(cutoff).commit()` only when at least one non-current snapshot predates `cutoff`.

## 6. Parameterized Telemetry Pipeline (`sql/01_telemetry_streaming_pipeline.sql` & `scripts/apply_telemetry_pipeline.sh`)

- `sql/01_telemetry_streaming_pipeline.sql` contains **zero** hardcoded credentials or endpoints; uses `psql` variable interpolation (`:'pg_user'`, `:'pg_password'`, `:'pg_db'`, `:'lakekeeper_uri'`, `:'lakekeeper_warehouse'`, `:'s3_endpoint'`, `:'aws_access_key_id'`, `:'aws_secret_access_key'`, `:'s3_region'`, `:'s3_path_style_access'`).
- `scripts/apply_telemetry_pipeline.sh` validates required environment variables and invokes `psql -v ... -f sql/01_telemetry_streaming_pipeline.sql`.
