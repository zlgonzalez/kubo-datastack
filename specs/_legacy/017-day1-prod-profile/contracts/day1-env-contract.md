# Environment & Secret Configuration Contract

**Feature**: `017-day1-prod-profile`  
**Applies to**: `.env.prod.example` (`docker-compose.prod.yml`) and `.env.cloud.example` (`docker-compose.cloud.yml`)

## 1. Day-1 Production Profile (`.env.prod.example` / `docker-compose.prod.yml`)

All required secrets MUST use Compose fail-fast interpolation (`${VAR:?VAR is required}`) so startup aborts immediately if any secret is missing or empty.

### PostgreSQL Core & TLS

| Variable | Required | Default | Validation / Notes |
|---|---|---|---|
| `POSTGRES_USER` | Yes | — | Superuser bootstrap account (admin/backup only; never used by app services) |
| `POSTGRES_PASSWORD` | Yes | — | Fail-fast `:?required` |
| `POSTGRES_DB` | Yes | `oltp` | Primary application database |
| `POSTGRES_TLS_CERT_DIR` | Yes | — | Host directory containing `server.crt` (`0644`) and `server.key` (`0600`, owned by UID 999 / `postgres`), mounted read-only at `/etc/postgresql/certs` |
| `KUBO_INTERNAL_NETWORK` | No | `kubo_internal` | Shared internal Docker network for sibling containers (`elderly-microservices`, `kubo-agents`) |

### Least-Privilege Service Roles (All Required, Fail-Fast)

| Variable | Required | Notes |
|---|---|---|
| `POSTGRES_MIGRATOR_PASSWORD` | Yes | Password for `migrator` role |
| `POSTGRES_API_APP_PASSWORD` | Yes | Password for `api_app` (`elderly-microservices`) role |
| `POSTGRES_AGENTS_APP_PASSWORD` | Yes | Password for `agents_app` (`kubo-agents`) role |
| `CONTEXT_ENGINE_RW_PASSWORD` | Yes | Password for `context_engine_rw` role |
| `CONTEXT_ENGINE_RO_PASSWORD` | Yes | Password for `context_engine_ro` role |

### Automated Encrypted Nightly Backups (Cloudflare R2 `kubo-backups`)

| Variable | Required | Default | Notes |
|---|---|---|---|
| `BACKUP_R2_ENDPOINT` | Yes | — | `https://<account_id>.r2.cloudflarestorage.com` (must start with `https://`) |
| `BACKUP_R2_BUCKET` | No | `kubo-backups` | Must differ from `LANCEDB_BUCKET` and `S3_BUCKET` |
| `BACKUP_R2_ACCESS_KEY_ID` | Yes | — | Scoped R2 API token for `kubo-backups` |
| `BACKUP_R2_SECRET_ACCESS_KEY` | Yes | — | Scoped R2 secret |
| `BACKUP_ENCRYPTION_METHOD` | No | `age` | `age` (recommended asymmetric public key) or `gpg` |
| `BACKUP_AGE_RECIPIENT` | Conditional | — | Required when `BACKUP_ENCRYPTION_METHOD=age` (`age1...` public key) |
| `BACKUP_GPG_RECIPIENT` | Conditional | — | Required when `BACKUP_ENCRYPTION_METHOD=gpg` |
| `BACKUP_RETENTION_DAYS` | No | `14` | Positive integer; remote backups older than this are pruned after a successful upload |

### Production LanceDB on Cloudflare R2 (`kubo-lancedb`)

| Variable | Required | Default | Notes |
|---|---|---|---|
| `LANCEDB_BUCKET` | Yes | `kubo-lancedb` | Isolated from `BACKUP_R2_BUCKET` and `S3_BUCKET` |
| `LANCEDB_URI` | No | `s3://${LANCEDB_BUCKET}` | Explicit S3 URI override |
| `S3_ENDPOINT` | Yes | — | `https://<account_id>.r2.cloudflarestorage.com` |
| `S3_REGION` | No | `auto` | Cloudflare R2 standard region |
| `S3_PATH_STYLE_ACCESS` | No | `true` | Path-style access for R2 |
| `LANCEDB_ALLOW_HTTP` | Yes | `false` | MUST be `false` in production (HTTPS enforced) |
| `LANCEDB_RETENTION_DAYS` | No | `7` | Prunes LanceDB table versions older than 7 days |
| `AWS_ACCESS_KEY_ID` | Yes | — | Scoped R2 API token for `kubo-lancedb` |
| `AWS_SECRET_ACCESS_KEY` | Yes | — | Scoped R2 secret |

## 2. Phase-2 Deferred Cloud Analytics Profile (`.env.cloud.example` / `docker-compose.cloud.yml`)

In addition to required PostgreSQL, Context Engine, and S3/R2 variables:

| Variable | Required | Default | Validation / Notes |
|---|---|---|---|
| `LAKEKEEPER_ENCRYPTION_KEY` | Yes | **None** (fallback removed) | Fail-fast `${LAKEKEEPER_ENCRYPTION_KEY:?required}`; ≥32-byte random secret |
| `RISINGWAVE_VERSION` | No | `v2.2.2` | Pinned image tag (no `:latest`) |
| `LAKEKEEPER_VERSION` | No | `v0.15.1` | Pinned image tag |
| `CDC_TABLE_ALLOWLIST` | Yes | — | Comma-separated `schema.table` list of approved non-PHI tables (or path via `CDC_ALLOWLIST_FILE=config/cdc_allowlist.txt`) |
| `RETENTION_DAYS` | No | `7` | Integer `>= 0`; honored by `scripts/compact_lakekeeper.py` |
| `LAKEKEEPER__OPENID_PROVIDER_URI` | Phase-2 Pre-Exposure | — | Documented OIDC prerequisite before exposing Lakekeeper beyond `127.0.0.1` |
| `LAKEKEEPER__OPENID_AUDIENCE` | Phase-2 Pre-Exposure | — | Documented OIDC audience prerequisite |
| `RISINGWAVE_USER` / `RISINGWAVE_PASSWORD` | Phase-2 Pre-Exposure | — | Documented RisingWave auth prerequisite before exposing beyond `127.0.0.1` |
