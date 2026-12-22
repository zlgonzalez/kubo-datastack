# Quickstart: Day-1 4 GB VPS Production Deployment & Operations

**Feature**: `017-day1-prod-profile`

## 1. Prepare TLS Certificates & Production Secrets on the 4 GB VPS

1. Copy `.env.prod.example` to `.env.prod` (`chmod 600 .env.prod`) and populate all required secrets:
   - Strong random passwords for `POSTGRES_PASSWORD`, `POSTGRES_MIGRATOR_PASSWORD`, `POSTGRES_API_APP_PASSWORD`, `POSTGRES_AGENTS_APP_PASSWORD`, `CONTEXT_ENGINE_RW_PASSWORD`, `CONTEXT_ENGINE_RO_PASSWORD`.
   - Cloudflare R2 credentials for `kubo-backups` (`BACKUP_R2_*`) and `kubo-lancedb` (`AWS_*`, `S3_ENDPOINT`, `LANCEDB_BUCKET=kubo-lancedb`, `LANCEDB_ALLOW_HTTP=false`).
   - An `age` public key (`age-keygen` run **off-host** in a secure vault) set in `BACKUP_AGE_RECIPIENT`. Keep the `age` private key offline/in your secrets manager.
2. Provision PostgreSQL TLS server certificates into `${POSTGRES_TLS_CERT_DIR}`:
   - `server.crt` (`0644`), `server.key` (`0600`, owned by UID `999` / `postgres`).

## 2. Launch Day-1 Minimal Production Stack

```bash
make up-prod
# Equivalent to:
# docker compose --env-file .env.prod -f docker-compose.prod.yml up -d
```

Verify:
- Only `datastack-postgres-prod` is running (`docker compose -f docker-compose.prod.yml ps`).
- Memory ceiling is `512M` (`docker inspect datastack-postgres-prod --format '{{.HostConfig.Memory}}'`).
- Zero host ports published (`docker port datastack-postgres-prod` is empty).
- `wal_level = replica`, `ssl = on`, `max_replication_slots = 0`.
- `elderly-microservices` connects as `api_app` with `sslmode=require` over the `kubo_internal` Docker network; `kubo-agents` connects as `agents_app` / `context_engine_ro` with `sslmode=require`.

## 3. Schedule Nightly Encrypted Backups & Daily LanceDB Compaction

Add host cron entries (or systemd timers) on the VPS so zero idle maintenance containers consume RAM:

```cron
# Nightly encrypted PostgreSQL backup to Cloudflare R2 (kubo-backups, 14-day retention) at 02:00 UTC
0 2 * * * cd /opt/kubo-datastack && docker compose --env-file .env.prod -f docker-compose.prod.yml --profile ops run --rm backup >> /var/log/kubo-backup.log 2>&1

# Daily one-shot LanceDB compaction on Cloudflare R2 (kubo-lancedb) at 03:00 UTC
0 3 * * * cd /opt/kubo-datastack && docker compose --env-file .env.prod -f docker-compose.prod.yml --profile ops run --rm lancedb-compactor >> /var/log/kubo-lancedb-compact.log 2>&1
```

Alternatively, enable the GitHub Actions workflow `.github/workflows/lancedb-compaction.yml` with R2 secrets configured in GitHub Environments so LanceDB compaction runs completely off-VPS.

## 4. Run Restore Verification

```bash
BACKUP_AGE_IDENTITY_FILE=/secure/path/backup.age.key make prod-verify-restore
```

Or trigger `.github/workflows/verify-restore.yml` manually via GitHub Actions `workflow_dispatch`.

## 5. Phase-2 Analytics Activation Prerequisites (Deferred)

Before enabling `docker-compose.cloud.yml` on a dedicated analytics host in Phase 2:
1. Provision a 32+ byte random `LAKEKEEPER_ENCRYPTION_KEY` and all required DB/R2 secrets in `.env.cloud`.
2. Populate `config/cdc_allowlist.txt` (or `CDC_TABLE_ALLOWLIST`) with **only** approved non-PHI `schema.table` entries.
3. Keep ports `5432`, `8181`, `4566`, `5691` bound to `127.0.0.1` (access via SSH tunnel or private VPN). Before exposing Lakekeeper or RisingWave to any network beyond loopback, configure Lakekeeper OIDC (`LAKEKEEPER__OPENID_PROVIDER_URI`, `LAKEKEEPER__OPENID_AUDIENCE`) and RisingWave authentication + TLS as documented in `README.md`.
