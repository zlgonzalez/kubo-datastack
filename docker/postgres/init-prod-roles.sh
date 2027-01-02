#!/usr/bin/env bash
# ==============================================================================
# Day-1 Production Least-Privilege Role Bootstrap (Idempotent)
# ==============================================================================
# Provisions three non-superuser service roles in `${POSTGRES_DB}` (+ Context
# Engine RO membership for `agents_app`):
#   - migrator   : Schema DDL owner for `${POSTGRES_DB}` (public + agents schemas)
#   - api_app    : DML-only role for elderly-microservices on `${POSTGRES_DB}.public`
#   - agents_app : DML-only role for kubo-agents on `${POSTGRES_DB}.agents` +
#                  read-only membership in `context_engine_ro`
#
# All passwords are read via PG16 `\getenv` (never passed on `psql` argv).
# ==============================================================================
set -euo pipefail

: "${POSTGRES_MIGRATOR_PASSWORD:?POSTGRES_MIGRATOR_PASSWORD is required}"
: "${POSTGRES_API_APP_PASSWORD:?POSTGRES_API_APP_PASSWORD is required}"
: "${POSTGRES_AGENTS_APP_PASSWORD:?POSTGRES_AGENTS_APP_PASSWORD is required}"

PG_SUPERUSER="${POSTGRES_USER:-postgres}"
PG_TARGET_DB="${POSTGRES_DB:-oltp}"

export POSTGRES_MIGRATOR_PASSWORD
export POSTGRES_API_APP_PASSWORD
export POSTGRES_AGENTS_APP_PASSWORD
export PG_TARGET_DB

psql -v ON_ERROR_STOP=1 \
    --username "${PG_SUPERUSER}" \
    --dbname "${PG_TARGET_DB}" <<'EOSQL'
\getenv migrator_pw POSTGRES_MIGRATOR_PASSWORD
\getenv api_app_pw POSTGRES_API_APP_PASSWORD
\getenv agents_app_pw POSTGRES_AGENTS_APP_PASSWORD
\getenv pg_target_db PG_TARGET_DB

SELECT set_config('kubo.migrator_pw', :'migrator_pw', false);
SELECT set_config('kubo.api_app_pw', :'api_app_pw', false);
SELECT set_config('kubo.agents_app_pw', :'agents_app_pw', false);
SELECT set_config('kubo.pg_target_db', :'pg_target_db', false);

DO $$
DECLARE
    m_pw text := current_setting('kubo.migrator_pw', true);
    api_pw text := current_setting('kubo.api_app_pw', true);
    ag_pw text := current_setting('kubo.agents_app_pw', true);
    target_db text := current_setting('kubo.pg_target_db', true);
BEGIN
    IF m_pw IS NULL OR length(trim(m_pw)) = 0 THEN
        RAISE EXCEPTION 'POSTGRES_MIGRATOR_PASSWORD must be non-empty';
    END IF;
    IF api_pw IS NULL OR length(trim(api_pw)) = 0 THEN
        RAISE EXCEPTION 'POSTGRES_API_APP_PASSWORD must be non-empty';
    END IF;
    IF ag_pw IS NULL OR length(trim(ag_pw)) = 0 THEN
        RAISE EXCEPTION 'POSTGRES_AGENTS_APP_PASSWORD must be non-empty';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'migrator') THEN
        EXECUTE format('CREATE ROLE migrator LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', m_pw);
    ELSE
        EXECUTE format('ALTER ROLE migrator WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', m_pw);
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'api_app') THEN
        EXECUTE format('CREATE ROLE api_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', api_pw);
    ELSE
        EXECUTE format('ALTER ROLE api_app WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', api_pw);
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'agents_app') THEN
        EXECUTE format('CREATE ROLE agents_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', ag_pw);
    ELSE
        EXECUTE format('ALTER ROLE agents_app WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD %L', ag_pw);
    END IF;

    -- Tighten database & PUBLIC schema defaults dynamically on target_db
    -- migrator needs CREATE ON DATABASE so PostgreSQL 16 permits idempotent CREATE SCHEMA IF NOT EXISTS
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', target_db);
    EXECUTE format('GRANT CONNECT, CREATE ON DATABASE %I TO migrator', target_db);
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO api_app', target_db);
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO agents_app', target_db);
END
$$;

-- Revoke ALL (both USAGE and CREATE) on public from PUBLIC so agents_app cannot inherit USAGE
REVOKE ALL ON SCHEMA public FROM PUBLIC;

-- Dedicated schema for kubo-agents operational state (isolated from elderly-microservices schemas)
CREATE SCHEMA IF NOT EXISTS agents AUTHORIZATION migrator;
REVOKE ALL ON SCHEMA agents FROM PUBLIC;

-- Pre-create agents.sessions owned by migrator so DML-only agents_app needs no DDL privileges
CREATE TABLE IF NOT EXISTS agents.sessions (
    session_id      TEXT PRIMARY KEY,
    tenant_id       TEXT NOT NULL,
    patient_id      TEXT NOT NULL,
    profile_json    JSONB NOT NULL,
    model           TEXT,
    regimen_json    JSONB,
    scorecard_json  JSONB,
    history_json    JSONB NOT NULL DEFAULT '[]'::jsonb,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
ALTER TABLE agents.sessions OWNER TO migrator;
CREATE INDEX IF NOT EXISTS idx_agents_sessions_tenant_patient
    ON agents.sessions (tenant_id, patient_id);
CREATE INDEX IF NOT EXISTS idx_agents_sessions_tenant_updated
    ON agents.sessions (tenant_id, updated_at DESC);

-- Pre-create all 13 elderly-microservices domain schemas owned by migrator so migrator
-- owns all schema/table/index DDL and api_app gets DML-only default privileges immediately.
DO $$
DECLARE
    s text;
    domain_schemas text[] := ARRAY[
        'auth', 'institution', 'patient', 'association', 'assessment',
        'activity', 'nutrition', 'mood', 'memory', 'media',
        'audit', 'telemetry', 'notification'
    ];
BEGIN
    FOREACH s IN ARRAY domain_schemas LOOP
        EXECUTE format('CREATE SCHEMA IF NOT EXISTS %I AUTHORIZATION migrator', s);
        EXECUTE format('REVOKE ALL ON SCHEMA %I FROM PUBLIC', s);
        EXECUTE format('REVOKE ALL ON SCHEMA %I FROM agents_app', s);
        EXECUTE format('GRANT ALL PRIVILEGES ON SCHEMA %I TO migrator', s);
        EXECUTE format('GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA %I TO migrator', s);
        EXECUTE format('GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA %I TO migrator', s);
        EXECUTE format('GRANT USAGE ON SCHEMA %I TO api_app', s);
        EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA %I TO api_app', s);
        EXECUTE format('GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA %I TO api_app', s);
        EXECUTE format('ALTER DEFAULT PRIVILEGES FOR ROLE migrator IN SCHEMA %I GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO api_app', s);
        EXECUTE format('ALTER DEFAULT PRIVILEGES FOR ROLE migrator IN SCHEMA %I GRANT USAGE, SELECT ON SEQUENCES TO api_app', s);
        EXECUTE format('REVOKE CREATE ON SCHEMA %I FROM api_app', s);
    END LOOP;
END
$$;

-- 1. migrator: schema DDL owner for public + agents schemas (no CREATEDB / no CREATE ON DATABASE)
GRANT USAGE, CREATE ON SCHEMA public TO migrator;
GRANT ALL PRIVILEGES ON SCHEMA agents TO migrator;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public, agents TO migrator;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public, agents TO migrator;

-- 2. api_app (elderly-microservices): DML-only on public, NO DDL, NO agents schema access
GRANT USAGE ON SCHEMA public TO api_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO api_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO api_app;
ALTER DEFAULT PRIVILEGES FOR ROLE migrator IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO api_app;
ALTER DEFAULT PRIVILEGES FOR ROLE migrator IN SCHEMA public
    GRANT USAGE, SELECT ON SEQUENCES TO api_app;
REVOKE CREATE ON SCHEMA public FROM api_app;

-- 3. agents_app (kubo-agents): DML-only on agents, NO access to public
GRANT USAGE ON SCHEMA agents TO agents_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA agents TO agents_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA agents TO agents_app;
ALTER DEFAULT PRIVILEGES FOR ROLE migrator IN SCHEMA agents
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO agents_app;
ALTER DEFAULT PRIVILEGES FOR ROLE migrator IN SCHEMA agents
    GRANT USAGE, SELECT ON SEQUENCES TO agents_app;
REVOKE ALL ON SCHEMA public FROM agents_app;

-- Grant read-only Context Engine membership to agents_app if context_engine_ro exists
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'context_engine_ro') THEN
        GRANT context_engine_ro TO agents_app;
    END IF;
END
$$;
EOSQL
