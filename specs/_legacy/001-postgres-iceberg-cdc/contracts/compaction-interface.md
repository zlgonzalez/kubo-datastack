# Contract: RisingWave Iceberg Compaction & Maintenance Interface

**Branch**: `001-postgres-iceberg-cdc`  
**Date**: 2026-10-02  
**Feature Spec**: [spec.md](../spec.md)

---

## 1. Compaction Execution Mechanism

Compaction merges accumulated Parquet data and delete files into optimized target-sized files directly through RisingWave's compaction interface.

### SQL Compaction Interface
Compaction is triggered by issuing an administrative compaction command against the active Iceberg sink or table:
```sql
ALTER TABLE lakehouse.orders_lakehouse COMPACT;
-- Or via sink maintenance command:
ALTER SINK orders_iceberg_sink COMPACT;
```

---

## 2. Compactor Runner Contract

The `compactor` container is a lightweight Alpine container running a cron-scheduled script (`scripts/run_compaction.sh`).

### Execution Parameters

| Parameter | Environment Variable | Default Value | Description |
|---|---|---|---|
| Schedule | `COMPACT_CRON` | `0 * * * *` | Supercronic/cron schedule expression (default: hourly) |
| Target Size | `COMPACT_TARGET_FILE_SIZE_MB` | `128` | Target uncompressed file size for merged Parquet files |
| Snapshot Retention | `RETENTION_DAYS` | `7` | Retention window for historical Iceberg snapshots |
| RisingWave Host | `RISINGWAVE_HOST` | `risingwave` | RisingWave frontend hostname |
| RisingWave Port | `RISINGWAVE_PORT` | `4566` | RisingWave frontend Postgres wire port |
| RisingWave Database | `RISINGWAVE_DB` | `dev` | Database name |
| RisingWave User | `RISINGWAVE_USER` | `root` | Database user |

### Exit Codes & Logging
- `0`: Compaction completed successfully; new snapshot committed.
- `1`: Network or connection failure reaching RisingWave.
- `2`: SQL execution error during compaction statement.
- Logs format: Structured ISO-8601 timestamps:
  ```text
  [2026-10-02T22:00:00Z] [INFO] Starting scheduled compaction for table lakehouse.orders_lakehouse
  [2026-10-02T22:00:12Z] [INFO] Compaction completed successfully. Consolidated 42 data files into 1 file.
  ```
