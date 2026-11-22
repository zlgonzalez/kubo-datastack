# Implementation Research: Generic Pipeline Management for Postgres CDC to Iceberg on S3

**Branch**: `001-postgres-iceberg-cdc`  
**Date**: 2026-10-02  
**Feature Spec**: [spec.md](./spec.md)

---

## 1. Generic Table Management Architecture

### Decision
Implement a **Generic Pipeline Manager** (`scripts/manage_pipeline.py` and CLI wrapper `make register-table TABLE=<name>`) that introspects PostgreSQL's system catalog (`information_schema` and `pg_catalog`) to dynamically discover columns, data types, and primary key constraints, and automatically generate and apply:
1. PostgreSQL logical publication registration and `REPLICA IDENTITY FULL`.
2. RisingWave native PostgreSQL CDC source table DDL (`<table_name>_source`).
3. RisingWave Iceberg sink DDL (`<table_name>_iceberg_sink`) pointing to Lakekeeper REST catalog on S3.

The existing hardcoded SQL scripts (`orders`, `customers`) are refactored into **test data / example fixtures** under `examples/ecommerce/` and `test/fixtures/`.

### Rationale
- **Decoupled Application Lifecycle**: Any external application (FastAPI, Go, Node.js, Spring, etc.) using PostgreSQL can define its tables using its own ORM or migrations (Alembic, Flyway, Prisma, Liquibase). The application or operator simply runs a single register command to automatically establish real-time CDC ingestion into Iceberg.
- **Zero Schema Drift**: Introspecting PostgreSQL directly ensures 100% type fidelity, primary key alignment, and eliminates manual SQL synchronization between PostgreSQL and RisingWave.
- **MicroVM & Dependency Simplicity**: Implemented in Python 3 using standard libraries and lightweight PostgreSQL connectivity (`psycopg2-binary` or zero-dependency `psql` wrapper), avoiding heavyweight frameworks.

### Alternatives Considered
- **Hardcoded SQL DDL (Previous approach)**: Rejected because it tightly coupled the stack to a single test schema (`orders`, `customers`) and required manual DDL maintenance for new tables.
- **Declarative YAML/JSON DDL**: Requires developers to write schemas twice (once for their database migrations, once in YAML for the data stack). Rejected in favor of direct PostgreSQL introspection.
- **Kafka Connect Schema Registry (Debezium + Avro)**: Heavyweight JVM infrastructure that contradicts our microVM resource budget (≤ 2.5 GB RAM).

---

## 2. Dynamic PostgreSQL to RisingWave & Iceberg Type Mapping

### Decision
Implement a robust type mapping engine that converts PostgreSQL logical data types into RisingWave SQL types and Apache Iceberg/Parquet types:

| PostgreSQL Type | RisingWave Source Type | Iceberg / Parquet Target Type |
|---|---|---|
| `VARCHAR`, `TEXT`, `CHAR`, `UUID`, `CITEXT` | `VARCHAR` | `string` |
| `INTEGER`, `INT`, `INT4`, `SERIAL` | `INT` | `int` |
| `BIGINT`, `INT8`, `BIGSERIAL` | `BIGINT` | `long` |
| `SMALLINT`, `INT2`, `SMALLSERIAL` | `SMALLINT` | `int` |
| `NUMERIC(p, s)`, `DECIMAL(p, s)` | `NUMERIC(p, s)` | `decimal(p, s)` |
| `REAL`, `FLOAT4` | `REAL` | `float` |
| `DOUBLE PRECISION`, `FLOAT8` | `DOUBLE PRECISION` | `double` |
| `BOOLEAN`, `BOOL` | `BOOLEAN` | `boolean` |
| `DATE` | `DATE` | `date` |
| `TIME`, `TIME WITHOUT TIME ZONE` | `TIME` | `time` |
| `TIMESTAMP`, `TIMESTAMP WITHOUT TIME ZONE` | `TIMESTAMP` | `timestamp` |
| `TIMESTAMPTZ`, `TIMESTAMP WITH TIME ZONE` | `TIMESTAMPTZ` | `timestamptz` |
| `JSON`, `JSONB` | `JSONB` | `string` |
| `BYTEA` | `BYTEA` | `binary` |

### Rationale
- Covers >95% of standard OLTP application schemas.
- Translates PostgreSQL primary keys into RisingWave `PRIMARY KEY (...)` clauses and Iceberg `primary_key = '...'` sink parameters to ensure consistent row upserts and deletions.

---

## 3. Test Data Separation & Modular Example Workloads

### Decision
Relocate all workload-specific DDL and transactional generators into `examples/ecommerce/`:
- `examples/ecommerce/schema.sql`: Sample `customers`, `orders`, and `order_items` tables.
- `examples/ecommerce/seed.sql`: Realistic transactional mutations (inserts, updates, deletes).
- `examples/ecommerce/generate_traffic.py`: Continuous stream simulator generating high-frequency transaction traffic for load testing.

### Rationale
- Clear boundary: Core repository provides generic, reusable data stack infrastructure.
- Applications can use the stack as a shared platform or embed it in test harnesses.
