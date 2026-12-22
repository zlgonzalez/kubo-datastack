# Data Model & Configuration Entities: Day-1 Production Profile & Phase-2 Analytics Hardening

**Feature**: `017-day1-prod-profile`  
**Date**: 2026-12-21  
**Spec**: [spec.md](./spec.md)

## 1. Deployment Profiles

| Profile | Compose File | Env Template | Services Running | Memory Ceiling | Network Binding | WAL Mode |
|---|---|---|---|---|---|---|
| **Day-1 Production** | `docker-compose.prod.yml` | `.env.prod.example` | `postgres` (always-on); `backup`, `lancedb-compactor` (`ops` profile, one-shot `restart: "no"`); restore verification via `scripts/verify_restore.sh` & `.github/workflows/verify-restore.yml` | ≤512 MB (`postgres`); 0 MB idle for ops jobs | Internal Docker network (`kubo_internal`), **zero** host port bindings, TLS required (`hostssl`) | `wal_level = replica`, `max_replication_slots = 0` |
| **Phase-2 Cloud Analytics** | `docker-compose.cloud.yml` | `.env.cloud.example` | `postgres`, `lakekeeper-migrate`, `lakekeeper`, `risingwave`, `risingwave-iceberg-compactor`, `compactor` | ~3.6 GB total (dedicated analytics host) | Loopback only (`127.0.0.1` for 5432, 8181, 4566, 5691) + internal network | `wal_level = logical` |
| **Local Development** | `docker-compose.yml` | `.env.example` | Full stack + local MinIO emulation | MicroVM dev limits | Localhost dev ports | `wal_level = logical` |

## 2. Database Service Roles & Privilege Matrix

All roles are **non-superuser** (`NOSUPERUSER NOCREATEDB NOCREATEROLE`), authenticated with `scram-sha-256` over TLS (`hostssl`), with passwords supplied exclusively via environment variables (never hardcoded in SQL).

| Role | Consumer | Target Database(s) | Privileges | Explicitly Denied |
|---|---|---|---|---|
| `migrator` | Schema migration runner | `oltp` | `CONNECT`, `CREATE` on database/app schemas; `OWNER` of application tables/sequences/functions; DDL execution | `SUPERUSER`, `REPLICATION`, `CREATEROLE`, `CREATEDB` |
| `api_app` | `elderly-microservices` | `oltp` | `CONNECT`; `USAGE` on app schemas; `SELECT, INSERT, UPDATE, DELETE` on tables; `USAGE, SELECT` on sequences (including default privileges from `migrator`) | DDL (`CREATE`/`ALTER`/`DROP`), `TRUNCATE` (unless explicitly granted), `SUPERUSER`, access to `context_engine` |
| `agents_app` | `kubo-agents` | `oltp` (`agents` schema only), `context_engine` (inherits `context_engine_ro`) | `CONNECT` on `oltp`; `USAGE` + `SELECT, INSERT, UPDATE, DELETE` on tables and `USAGE, SELECT` on sequences in dedicated `agents` schema (including default privileges from `migrator`); `GRANT context_engine_ro TO agents_app` for read-only Context Engine queries | `SUPERUSER`, any DDL (`CREATE`/`ALTER`/`DROP`), any access to `public` or other `elderly-microservices` schemas in `oltp`, writes to `context_engine` |
| `context_engine_rw` | Context Engine sync/migrations | `context_engine` | `CONNECT`, `CREATE`, `ag_catalog` + `context_graph` + Context Engine schema R/W | `SUPERUSER`, access to `oltp` |
| `context_engine_ro` | Context Engine MCP/HTTP query | `context_engine` | `default_transaction_read_only = on`, `statement_timeout = 3000ms`, `SELECT` on Context Engine schemas | Any writes, `CREATE` on `public`, `SUPERUSER`, access to `oltp` |

## 3. Encrypted Backup Artifact (Cloudflare R2 `kubo-backups`)

- **Object Key Format**:
  - `s3://${BACKUP_R2_BUCKET}/postgres/${YYYY-MM-DD}/kubo-pg-${DB_NAME}-${YYYYMMDDTHHMMSSZ}.dump.age` (or `.dump.gpg` when `BACKUP_ENCRYPTION_METHOD=gpg`)
  - Sidecar checksum: `...dump.age.sha256`
  - Service roles (`migrator`, `api_app`, `agents_app`, `context_engine_rw`, `context_engine_ro`) are idempotently provisioned from environment secrets via `init-prod-roles.sh` / `init-context-engine.sh`, so per-database custom dumps restore cleanly without superuser role conflicts.
- **Validation Rules**:
  - Encryption key (`BACKUP_AGE_RECIPIENT` for `age`, or `BACKUP_GPG_RECIPIENT`/`BACKUP_GPG_PASSPHRASE` for `gpg`) MUST be non-empty before `pg_dump` starts; fail fast otherwise.
  - R2 endpoint MUST use `https://`.
  - `BACKUP_R2_BUCKET` MUST NOT equal `LANCEDB_BUCKET` or `S3_BUCKET`.
  - `BACKUP_RETENTION_DAYS` MUST be a positive integer (default `14`).
- **Lifecycle State Transitions**:
  1. `DUMPING` → `pg_dump` writes to `0700` temp workspace
  2. `ENCRYPTING` → `age`/`gpg` produces encrypted archive + SHA-256 checksum; plaintext dump never hits disk (piped directly)
  3. `UPLOADING` → uploaded to Cloudflare R2 over HTTPS
  4. `PRUNING` → objects older than `BACKUP_RETENTION_DAYS` deleted only after upload succeeds
  5. `CLEANED` → `trap` removes temp workspace unconditionally on success or failure

## 4. Non-PHI CDC Table Allowlist (Phase-2 Analytics)

- **Format**: Explicit list of `schema.table` entries provided via `--allowlist` CLI argument, `CDC_TABLE_ALLOWLIST` environment variable (comma-separated), or `config/cdc_allowlist.txt` (newline-separated, `#` comments ignored).
- **Identifier Validation Rule**: Every `schema` and `table` name MUST match `^[a-zA-Z_][a-zA-Z0-9_]{0,62}$` before any SQL construction.
- **Safety Invariants**:
  - Default `sync-all` behavior MUST require an explicit non-PHI allowlist rather than defaulting to `--schema all`.
  - Empty or missing allowlist MUST fail fast with exit code `2` unless `--allow-all-schemas` is explicitly passed in non-production local mode.
  - Any allowlisted table lacking a primary key or missing in PostgreSQL is logged explicitly and reported in the summary.

## 5. Iceberg Snapshot Retention State (Phase-2 Compaction)

- **Input**: `RETENTION_DAYS` environment variable (default `7`) or `--retention-days <int>` CLI flag.
- **Validation Rule**: Must be an integer `>= 0`; negative or non-integer values fail fast with exit code `2`.
- **Cutoff Calculation**: `cutoff_utc = datetime.now(timezone.utc) - timedelta(days=retention_days)`.
- **Expiration Rule**: Expire only snapshots with `timestamp_ms < int(cutoff_utc.timestamp() * 1000)` while always retaining the current live snapshot.
