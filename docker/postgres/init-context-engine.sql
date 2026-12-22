-- Idempotently initialize dedicated Context Engine database, Apache AGE graph, extensions,
-- CocoIndex state schema, read-write migration/sync role, and least-privilege read-only query role.
--
-- SECURITY: Never hardcode role passwords in this file. Passwords are read from the
-- process environment via PostgreSQL 16 `\getenv` (keeping secrets out of `psql` argv).

\getenv context_engine_rw_password CONTEXT_ENGINE_RW_PASSWORD
\getenv context_engine_ro_password CONTEXT_ENGINE_RO_PASSWORD

\if :{?context_engine_rw_password}
\else
  \echo 'ERROR: CONTEXT_ENGINE_RW_PASSWORD environment variable is required'
  \quit 1
\endif

\if :{?context_engine_ro_password}
\else
  \echo 'ERROR: CONTEXT_ENGINE_RO_PASSWORD environment variable is required'
  \quit 1
\endif

SELECT 'CREATE DATABASE context_engine'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'context_engine')\gexec

REVOKE ALL ON DATABASE context_engine FROM PUBLIC;
ALTER DATABASE context_engine SET session_preload_libraries = 'age';

\connect context_engine

REVOKE ALL ON SCHEMA public FROM PUBLIC;

CREATE EXTENSION IF NOT EXISTS age;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS fuzzystrmatch;

LOAD 'age';
SET search_path = ag_catalog, "$user", public;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM ag_catalog.ag_graph WHERE name = 'context_graph') THEN
        PERFORM ag_catalog.create_graph('context_graph');
    END IF;
END
$$;

CREATE SCHEMA IF NOT EXISTS cocoindex_state;
CREATE SCHEMA IF NOT EXISTS registry;
CREATE SCHEMA IF NOT EXISTS graph_mirror;
CREATE SCHEMA IF NOT EXISTS linkage;
CREATE SCHEMA IF NOT EXISTS extraction;
CREATE SCHEMA IF NOT EXISTS acl;
CREATE SCHEMA IF NOT EXISTS query;
CREATE SCHEMA IF NOT EXISTS eval;

SELECT set_config('kubo.context_engine_rw_password', :'context_engine_rw_password', false);
SELECT set_config('kubo.context_engine_ro_password', :'context_engine_ro_password', false);

DO $$
DECLARE
    rw_pw text := current_setting('kubo.context_engine_rw_password', true);
    ro_pw text := current_setting('kubo.context_engine_ro_password', true);
BEGIN
    IF rw_pw IS NULL OR length(trim(rw_pw)) = 0 THEN
        RAISE EXCEPTION 'CONTEXT_ENGINE_RW_PASSWORD must be non-empty';
    END IF;
    IF ro_pw IS NULL OR length(trim(ro_pw)) = 0 THEN
        RAISE EXCEPTION 'CONTEXT_ENGINE_RO_PASSWORD must be non-empty';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'context_engine_rw') THEN
        EXECUTE format('CREATE ROLE context_engine_rw LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', rw_pw);
    ELSE
        EXECUTE format('ALTER ROLE context_engine_rw WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', rw_pw);
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'context_engine_ro') THEN
        EXECUTE format('CREATE ROLE context_engine_ro LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', ro_pw);
    ELSE
        EXECUTE format('ALTER ROLE context_engine_ro WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', ro_pw);
    END IF;
END
$$;

-- Read-write role privileges (migrations, CocoIndex sync, ingestion, CLI, Apache AGE graph writes)
GRANT CONNECT, CREATE ON DATABASE context_engine TO context_engine_rw;
GRANT USAGE ON SCHEMA ag_catalog TO context_engine_rw;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA ag_catalog TO context_engine_rw;
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA ag_catalog TO context_engine_rw;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA ag_catalog TO context_engine_rw;
ALTER SCHEMA context_graph OWNER TO context_engine_rw;
ALTER TABLE context_graph._ag_label_vertex OWNER TO context_engine_rw;
ALTER TABLE context_graph._ag_label_edge OWNER TO context_engine_rw;
ALTER SEQUENCE context_graph._label_id_seq OWNER TO context_engine_rw;
GRANT ALL PRIVILEGES ON SCHEMA public, context_graph, cocoindex_state, registry, graph_mirror, linkage, extraction, acl, query, eval TO context_engine_rw;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public, context_graph, cocoindex_state, registry, graph_mirror, linkage, extraction, acl, query, eval TO context_engine_rw;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public, context_graph, cocoindex_state, registry, graph_mirror, linkage, extraction, acl, query, eval TO context_engine_rw;
ALTER DEFAULT PRIVILEGES IN SCHEMA public, context_graph, cocoindex_state, registry, graph_mirror, linkage, extraction, acl, query, eval
    GRANT ALL PRIVILEGES ON TABLES TO context_engine_rw;
ALTER DEFAULT PRIVILEGES IN SCHEMA public, context_graph, cocoindex_state, registry, graph_mirror, linkage, extraction, acl, query, eval
    GRANT ALL PRIVILEGES ON SEQUENCES TO context_engine_rw;

-- Read-only query role privileges (agent MCP / HTTP query server)
ALTER ROLE context_engine_ro SET default_transaction_read_only = on;
ALTER ROLE context_engine_ro SET statement_timeout = '3000ms';
ALTER ROLE context_engine_ro SET idle_in_transaction_session_timeout = '10000ms';
ALTER ROLE context_engine_ro SET search_path = ag_catalog, "$user", public;

GRANT CONNECT ON DATABASE context_engine TO context_engine_ro;
GRANT USAGE ON SCHEMA ag_catalog, registry, graph_mirror, linkage, extraction, acl, query, eval TO context_engine_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA registry, graph_mirror, linkage, extraction, acl, query, eval TO context_engine_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA registry, graph_mirror, linkage, extraction, acl, query, eval
    GRANT SELECT ON TABLES TO context_engine_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE context_engine_rw IN SCHEMA registry, graph_mirror, linkage, extraction, acl, query, eval
    GRANT SELECT ON TABLES TO context_engine_ro;
REVOKE ALL ON SCHEMA public FROM context_engine_ro;
