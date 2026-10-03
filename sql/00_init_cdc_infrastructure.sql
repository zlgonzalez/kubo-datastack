-- ==============================================================================
-- 00_init_cdc_infrastructure.sql: Generic PostgreSQL CDC Infrastructure
-- ==============================================================================

-- Create CDC logical publication if it does not already exist
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_publication WHERE pubname = 'pg_cdc_publication'
    ) THEN
        CREATE PUBLICATION pg_cdc_publication;
        RAISE NOTICE 'Publication pg_cdc_publication created successfully.';
    ELSE
        RAISE NOTICE 'Publication pg_cdc_publication already exists.';
    END IF;
END $$;
