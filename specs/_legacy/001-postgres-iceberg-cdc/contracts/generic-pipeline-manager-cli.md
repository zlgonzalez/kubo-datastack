# Contract: Generic Pipeline Manager CLI & Application Integration

**Branch**: `001-postgres-iceberg-cdc`  
**Date**: 2026-10-02  
**Feature Spec**: [spec.md](../spec.md)

---

## 1. CLI Commands Specification

The pipeline manager is executable as `python3 scripts/manage_pipeline.py <command> [options]` or via Makefile shortcuts (`make register-table TABLE=<name>`, `make sync-all`, `make list-tables`).

### Command: `register-table`
Registers an existing PostgreSQL table into the CDC -> RisingWave -> Iceberg pipeline.

```bash
python3 scripts/manage_pipeline.py register-table --table <table_name> [--schema <schema_name>] [--partition-by <col>]
```

**Workflow Executed**:
1. Queries PostgreSQL `information_schema.columns` and `table_constraints` to extract columns, types, nullability, and primary key(s).
2. Executes `ALTER TABLE <schema>.<table_name> REPLICA IDENTITY FULL;` on PostgreSQL.
3. Executes `ALTER PUBLICATION pg_cdc_publication ADD TABLE <schema>.<table_name>;` on PostgreSQL.
4. Generates and executes RisingWave `CREATE TABLE IF NOT EXISTS <table_name>_source (...) WITH (connector='postgres-cdc', ...);`.
5. Generates and executes RisingWave `CREATE SINK IF NOT EXISTS <table_name>_iceberg_sink FROM <table_name>_source WITH (connector='iceberg', ...);`.

**Exit Codes**:
- `0`: Table successfully registered; CDC streaming and Iceberg sink active.
- `1`: Table does not exist in PostgreSQL or has no primary key defined.
- `2`: Network or authentication failure connecting to PostgreSQL or RisingWave.

---

### Command: `sync-all`
Discovers all user tables in the specified PostgreSQL schema and automatically registers any tables that are not yet active in RisingWave.

```bash
python3 scripts/manage_pipeline.py sync-all [--schema <schema_name>]
```

---

### Command: `list-tables`
Displays an observability matrix of tables across PostgreSQL, RisingWave, and Lakekeeper Iceberg catalog.

```bash
python3 scripts/manage_pipeline.py list-tables
```

**Output Example**:
```text
| Table Name   | Primary Key | In Publication | RW Source | RW Iceberg Sink | Status |
|--------------|-------------|----------------|-----------|-----------------|--------|
| customers    | customer_id | YES            | YES       | YES             | ACTIVE |
| orders       | order_id    | YES            | YES       | YES             | ACTIVE |
| order_items  | item_id     | YES            | YES       | YES             | ACTIVE |
```

---

### Command: `drop-table`
Deregisters a table from the pipeline (drops RisingWave sink, drops RisingWave source, removes from publication).

```bash
python3 scripts/manage_pipeline.py drop-table --table <table_name>
```

---

### Command: `compact-table`
Triggers on-demand Iceberg compaction for a specific table or all active tables.

```bash
python3 scripts/manage_pipeline.py compact-table [--table <table_name>]
```
