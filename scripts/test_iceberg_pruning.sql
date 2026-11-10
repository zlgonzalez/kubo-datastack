-- ==============================================================================
-- test_iceberg_pruning.sql: DuckDB Iceberg Partition Pruning Verification
-- ==============================================================================

INSTALL iceberg;
LOAD iceberg;

-- Configure S3 credentials for MinIO
SET s3_endpoint='localhost:9000';
SET s3_access_key_id='minioadmin';
SET s3_secret_access_key='minioadmin';
SET s3_use_ssl=false;
SET s3_url_style='path';

-- EXPLAIN query to confirm partition pruning on days(timestamp) and category
EXPLAIN
SELECT 
    event_id, 
    app_version, 
    event_name, 
    payload 
FROM iceberg_scan('s3://warehouse/iceberg/telemetry/events')
WHERE category = 'CRASH_AND_EXCEPTIONS' 
  AND timestamp >= CURRENT_DATE - INTERVAL 1 DAY;
