-- Initialize dedicated Context Engine database, Apache AGE graph, extensions,
-- CocoIndex state schema, and least-privilege read-only query role.

CREATE DATABASE context_engine;

\connect context_engine

CREATE EXTENSION IF NOT EXISTS age;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS fuzzystrmatch;

LOAD 'age';
SET search_path = ag_catalog, "$user", public;

SELECT create_graph('context_graph');

CREATE SCHEMA IF NOT EXISTS cocoindex_state;
CREATE SCHEMA IF NOT EXISTS registry;
CREATE SCHEMA IF NOT EXISTS graph_mirror;
CREATE SCHEMA IF NOT EXISTS linkage;
CREATE SCHEMA IF NOT EXISTS extraction;
CREATE SCHEMA IF NOT EXISTS acl;
CREATE SCHEMA IF NOT EXISTS query;
CREATE SCHEMA IF NOT EXISTS eval;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'context_engine_ro') THEN
        CREATE ROLE context_engine_ro LOGIN PASSWORD 'context_engine_ro';
    END IF;
END
$$;

ALTER ROLE context_engine_ro SET default_transaction_read_only = on;
ALTER ROLE context_engine_ro SET statement_timeout = '3000ms';
ALTER ROLE context_engine_ro SET idle_in_transaction_session_timeout = '10000ms';
ALTER ROLE context_engine_ro SET search_path = ag_catalog, "$user", public;

GRANT CONNECT ON DATABASE context_engine TO context_engine_ro;
GRANT USAGE ON SCHEMA ag_catalog, context_graph, registry, graph_mirror, linkage, extraction, acl, query, eval TO context_engine_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA context_graph, registry, graph_mirror, linkage, extraction, acl, query, eval TO context_engine_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA context_graph, registry, graph_mirror, linkage, extraction, acl, query, eval
    GRANT SELECT ON TABLES TO context_engine_ro;
-- Allow query service audit-log inserts only via dedicated audit table grant or rw audit pool
REVOKE CREATE ON SCHEMA public FROM context_engine_ro;
