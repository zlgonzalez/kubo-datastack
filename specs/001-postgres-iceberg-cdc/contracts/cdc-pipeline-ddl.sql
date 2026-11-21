-- =============================================================================
-- Contract: SQL DDL for PostgreSQL CDC to Iceberg via RisingWave & Lakekeeper
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. PostgreSQL Source Setup
-- -----------------------------------------------------------------------------

-- Ensure WAL logical level is enabled:
-- postgresql.conf: wal_level = logical, max_wal_senders = 10, max_replication_slots = 10

CREATE TABLE IF NOT EXISTS public.orders (
    order_id        VARCHAR(36) PRIMARY KEY,
    customer_id     VARCHAR(36) NOT NULL,
    amount          NUMERIC(12, 2) NOT NULL,
    currency        VARCHAR(3) NOT NULL DEFAULT 'USD',
    status          VARCHAR(50) NOT NULL DEFAULT 'pending',
    order_date      DATE NOT NULL DEFAULT CURRENT_DATE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Replication publication
DROP PUBLICATION IF EXISTS pg_cdc_publication;
CREATE PUBLICATION pg_cdc_publication FOR TABLE public.orders;

-- -----------------------------------------------------------------------------
-- 2. RisingWave Ingestion & CDC Source (Two-Step Shared Source Pattern)
-- -----------------------------------------------------------------------------

-- Step 1: Shared PostgreSQL CDC connection source (no schema, no FORMAT)
CREATE SOURCE IF NOT EXISTS pg_cdc_source WITH (
    connector = 'postgres-cdc',
    hostname = 'postgres',
    port = '5432',
    username = '${POSTGRES_USER}',
    password = '${POSTGRES_PASSWORD}',
    database.name = '${POSTGRES_DB}',
    slot.name = 'rw_cdc_slot',
    publication.name = 'pg_cdc_publication'
);

-- Step 2: Per-table CDC ingestion table with Primary Key
CREATE TABLE IF NOT EXISTS orders_source (
    order_id        VARCHAR,
    customer_id     VARCHAR,
    amount          NUMERIC,
    currency        VARCHAR,
    status          VARCHAR,
    order_date      DATE,
    created_at      TIMESTAMPTZ,
    updated_at      TIMESTAMPTZ,
    PRIMARY KEY (order_id)
) FROM pg_cdc_source TABLE 'public.orders';

-- -----------------------------------------------------------------------------
-- 3. RisingWave Sink to Iceberg via Lakekeeper REST Catalog
-- -----------------------------------------------------------------------------

-- Run sink backfill asynchronously to avoid blocking the session on large tables
SET BACKGROUND_DDL = true;

CREATE SINK IF NOT EXISTS orders_iceberg_sink
FROM orders_source
WITH (
    connector = 'iceberg',
    type = 'upsert',
    primary_key = 'order_id',
    force_compaction = 'true',
    catalog.type = 'rest',
    catalog.uri = 'http://lakekeeper:8181/catalog',
    catalog.warehouse = 's3://${S3_BUCKET}/warehouse',
    database.name = 'lakehouse',
    table.name = 'orders_lakehouse',
    s3.endpoint = '${S3_ENDPOINT}',
    s3.access.key = '${AWS_ACCESS_KEY_ID}',
    s3.secret.key = '${AWS_SECRET_ACCESS_KEY}',
    s3.region = '${S3_REGION}',
    s3.path.style.access = '${S3_PATH_STYLE_ACCESS}',
    create_table_if_not_exists = 'true'
);
