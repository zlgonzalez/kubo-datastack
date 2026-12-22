-- ==============================================================================
-- 01_telemetry_streaming_pipeline.sql: RisingWave Streaming & Iceberg Lakehouse
-- ==============================================================================
-- SECURITY: Credentials and endpoints are parameterized via `psql -v` variables.
-- Execute via `scripts/apply_telemetry_pipeline.sh` rather than hardcoding secrets.
-- ==============================================================================

-- 1. Create Ingestion Streaming Source from PostgreSQL CDC
CREATE SOURCE IF NOT EXISTS pg_cdc_source WITH (
    connector = 'postgres-cdc',
    hostname = :'pg_host',
    port = :'pg_port',
    username = :'pg_user',
    password = :'pg_password',
    database.name = :'pg_db',
    slot.name = 'rw_cdc_slot',
    publication.name = 'pg_cdc_publication'
);

-- 2. Create CDC Ingestion Table with Primary Key and Event-Time Watermark (TTL)
-- WATERMARK ... WITH TTL propagates event-time watermarks downstream for EMIT ON WINDOW CLOSE
-- and allows RisingWave to evict expired state on CDC tables.
CREATE TABLE IF NOT EXISTS telemetry_telemetry_event_staging_source (
    event_id VARCHAR,
    received_at TIMESTAMPTZ,
    client_timestamp TIMESTAMPTZ,
    category VARCHAR,
    event_name VARCHAR,
    trace_id VARCHAR,
    span_id VARCHAR,
    app_version VARCHAR,
    device_info JSONB,
    payload JSONB,
    PRIMARY KEY (event_id),
    WATERMARK FOR received_at AS received_at - INTERVAL '1 MINUTE' WITH TTL
) FROM pg_cdc_source TABLE 'telemetry.telemetry_event_staging';

-- Run MV/index/sink backfills asynchronously so DDL does not block the session on large tables.
-- Monitor progress via: SELECT * FROM rw_catalog.rw_ddl_progress;
SET BACKGROUND_DDL = true;

-- 3. Materialized View: Rolling 5-Minute Unhandled Exception Spikes
CREATE MATERIALIZED VIEW IF NOT EXISTS mv_error_spikes_5m AS
SELECT
    window_start,
    window_end,
    app_version,
    event_name,
    COUNT(*) AS total_errors,
    COUNT(DISTINCT trace_id) AS distinct_traces,
    COUNT(DISTINCT device_info->>'device_model') AS impacted_device_models
FROM
    TUMBLE(
        telemetry_telemetry_event_staging_source,
        received_at,
        INTERVAL '5 MINUTE'
    )
WHERE
    category = 'CRASH_AND_EXCEPTIONS'
GROUP BY
    window_start,
    window_end,
    app_version,
    event_name
EMIT ON WINDOW CLOSE;

-- 4. Materialized View: Rolling 5-Minute P50, P95, and P99 Route Latency
CREATE MATERIALIZED VIEW IF NOT EXISTS mv_network_p95_5m AS
SELECT
    window_start,
    window_end,
    payload->>'route' AS route_pattern,
    (payload->>'http_status')::INT AS http_status,
    COUNT(*) AS request_count,
    PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY (payload->>'duration_ms')::DOUBLE PRECISION) AS p50_duration_ms,
    PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY (payload->>'duration_ms')::DOUBLE PRECISION) AS p95_duration_ms,
    PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY (payload->>'duration_ms')::DOUBLE PRECISION) AS p99_duration_ms
FROM
    TUMBLE(
        telemetry_telemetry_event_staging_source,
        received_at,
        INTERVAL '5 MINUTE'
    )
WHERE
    category = 'NETWORK_TRACING'
GROUP BY
    window_start,
    window_end,
    payload->>'route',
    (payload->>'http_status')::INT
EMIT ON WINDOW CLOSE;

-- 5. Streaming Sink to Lakekeeper REST Catalog (MinIO / Cloudflare R2 / AWS S3)
-- snapshot = 'false' prevents replaying historical rows as duplicates if the append-only sink
-- is recreated against an already-populated Iceberg table.
CREATE SINK IF NOT EXISTS iceberg_telemetry_sink
FROM telemetry_telemetry_event_staging_source
WITH (
    connector = 'iceberg',
    type = 'append-only',
    force_append_only = 'true',
    snapshot = 'false',
    catalog.type = 'rest',
    catalog.uri = :'lakekeeper_uri',
    catalog.warehouse = :'lakekeeper_warehouse',
    database.name = 'telemetry',
    table.name = 'events',
    s3.endpoint = :'s3_endpoint',
    s3.access.key = :'aws_access_key_id',
    s3.secret.key = :'aws_secret_access_key',
    s3.region = :'s3_region',
    s3.path.style.access = :'s3_path_style_access',
    create_table_if_not_exists = 'true'
);

-- Wait for background MV creation to register in catalog before creating dependent indexes
WAIT;

-- 6. Serving Indexes on Materialized Views
CREATE INDEX IF NOT EXISTS idx_mv_error_spikes_5m_app_window
    ON mv_error_spikes_5m (app_version, window_start);

CREATE INDEX IF NOT EXISTS idx_mv_network_p95_5m_route_window
    ON mv_network_p95_5m (route_pattern, window_start);

WAIT;
