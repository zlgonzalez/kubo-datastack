#!/usr/bin/env bash
set -euo pipefail

PG_CONTAINER="${PG_CONTAINER:-datastack-postgres}"
PG_USER="${POSTGRES_USER:-postgres}"
CE_DB="${CONTEXT_ENGINE_DB:-context_engine}"

echo "Checking Apache AGE, pg_trgm, fuzzystrmatch, and context_graph in $CE_DB..."
docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d "$CE_DB" -v ON_ERROR_STOP=1 -c "
  SELECT extname, extversion FROM pg_extension WHERE extname IN ('age', 'pg_trgm', 'fuzzystrmatch') ORDER BY extname;
  LOAD 'age';
  SET search_path = ag_catalog, \"\$user\", public;
  SELECT name FROM ag_graph WHERE name = 'context_graph';
  SHOW wal_level;
"

echo "Checking context_engine_ro read-only enforcement..."
if docker exec "$PG_CONTAINER" psql -U context_engine_ro -d "$CE_DB" -v ON_ERROR_STOP=1 -c "CREATE TABLE should_fail(id int);" >/dev/null 2>&1; then
  echo "ERROR: context_engine_ro was able to execute DDL!" >&2
  exit 1
fi
echo "OK: context_engine_ro rejected write attempt as expected."
