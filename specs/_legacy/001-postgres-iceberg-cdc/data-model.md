# Data Model: Generic Pipeline Management for Postgres CDC to Iceberg on S3

**Branch**: `001-postgres-iceberg-cdc`  
**Date**: 2026-10-02  
**Feature Spec**: [spec.md](./spec.md)

---

## 1. Generic Table & Schema Introspection Model

The pipeline manager interacts with PostgreSQL's system catalogs to dynamically extract metadata for any application table:

### Table Metadata Entity
```json
{
  "schema_name": "public",
  "table_name": "orders",
  "columns": [
    {
      "name": "order_id",
      "pg_type": "varchar",
      "is_nullable": false,
      "ordinal_position": 1,
      "is_primary_key": true
    },
    {
      "name": "customer_id",
      "pg_type": "varchar",
      "is_nullable": false,
      "ordinal_position": 2,
      "is_primary_key": false
    },
    {
      "name": "amount",
      "pg_type": "numeric",
      "numeric_precision": 12,
      "numeric_scale": 2,
      "is_nullable": false,
      "ordinal_position": 3,
      "is_primary_key": false
    },
    {
      "name": "created_at",
      "pg_type": "timestamp with time zone",
      "is_nullable": false,
      "ordinal_position": 4,
      "is_primary_key": false
    }
  ],
  "primary_keys": ["order_id"],
  "has_replica_identity": true,
  "publication_member": true
}
```

---

## 2. Dynamic Pipeline Generation Entities

### Generated RisingWave Source Entity
- **Name**: `<table_name>_source`
- **Columns**: Derived directly from the introspected columns with PostgreSQL-to-RisingWave type mapping.
- **Connector**: `postgres-cdc`
- **Replication Slot**: Configurable (default `rw_cdc_slot`)
- **Primary Key**: Formed from the table's composite or single primary key.

### Generated RisingWave Iceberg Sink Entity
- **Name**: `<table_name>_iceberg_sink`
- **Source**: `<table_name>_source`
- **Catalog**: Lakekeeper REST catalog at `${LAKEKEEPER_URI}`
- **Warehouse**: `${LAKEKEEPER_WAREHOUSE}`
- **Target Table**: `lakehouse.<table_name>_lakehouse`
- **Sink Type**: `upsert`
- **Primary Key**: Matching source primary key.

---

## 3. Example Application Schema (Test Fixture: E-Commerce Domain)

The test schema is located under `examples/ecommerce/schema.sql` to demonstrate multi-table application integration:

```sql
-- Customers Table
CREATE TABLE IF NOT EXISTS public.customers (
    customer_id     VARCHAR(36) PRIMARY KEY,
    name            VARCHAR(255) NOT NULL,
    email           VARCHAR(255) UNIQUE NOT NULL,
    status          VARCHAR(50) NOT NULL DEFAULT 'active',
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Orders Table
CREATE TABLE IF NOT EXISTS public.orders (
    order_id        VARCHAR(36) PRIMARY KEY,
    customer_id     VARCHAR(36) NOT NULL REFERENCES public.customers(customer_id),
    amount          NUMERIC(12, 2) NOT NULL,
    currency        VARCHAR(3) NOT NULL DEFAULT 'USD',
    status          VARCHAR(50) NOT NULL DEFAULT 'pending',
    order_date      DATE NOT NULL DEFAULT CURRENT_DATE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Order Items Table
CREATE TABLE IF NOT EXISTS public.order_items (
    item_id         VARCHAR(36) PRIMARY KEY,
    order_id        VARCHAR(36) NOT NULL REFERENCES public.orders(order_id) ON DELETE CASCADE,
    product_name    VARCHAR(255) NOT NULL,
    quantity        INT NOT NULL DEFAULT 1,
    unit_price      NUMERIC(10, 2) NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
```
