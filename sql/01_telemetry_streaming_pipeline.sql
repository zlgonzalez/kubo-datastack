-- ==============================================================================
-- 01_telemetry_streaming_pipeline.sql: RisingWave Streaming & Iceberg Lakehouse
-- ==============================================================================

-- 1. Create Ingestion Streaming Source from PostgreSQL / Neon CDC
CREATE SOURCE IF NOT EXISTS pg_cdc_source WITH (
    connector = 'postgres-cdc',
    hostname = 'postgres',
    port = '5432',
    username = 'postgres',
    password = 'postgres',
    database.name = 'oltp',
    slot.name = 'rw_cdc_slot',
    publication.name = 'pg_cdc_publication'
);

-- 2. Create CDC Ingestion Table with Primary Key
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
    PRIMARY KEY (event_id)
) FROM pg_cdc_source TABLE 'telemetry.telemetry_event_staging';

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
    event_name;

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
    (payload->>'http_status')::INT;

-- 5. Streaming Sink to Lakekeeper REST Catalog (MinIO / Cloudflare R2)
CREATE SINK IF NOT EXISTS iceberg_telemetry_sink
FROM telemetry_telemetry_event_staging_source
WITH (
    connector = 'iceberg',
    type = 'append-only',
    force_append_only = 'true',
    catalog.type = 'rest',
    catalog.uri = 'http://lakekeeper:8181/catalog',
    catalog.warehouse = 'lakehouse',
    database.name = 'telemetry',
    table.name = 'events',
    s3.endpoint = 'http://minio:9000',
    s3.access.key = 'minioadmin',
    s3.secret.key = 'minioadmin',
    s3.region = 'us-east-1',
    s3.path.style.access = 'true',
    create_table_if_not_exists = 'true'
);
