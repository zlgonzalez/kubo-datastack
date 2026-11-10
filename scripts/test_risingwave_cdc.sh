#!/usr/bin/env bash
# ==============================================================================
# test_risingwave_cdc.sh: Verifies RisingWave CDC source & materialized view
# ==============================================================================
set -euo pipefail

RW_HOST="${RISINGWAVE_HOST:-localhost}"
RW_PORT="${RISINGWAVE_PORT:-4566}"
RW_USER="${RISINGWAVE_USER:-root}"
RW_DB="${RISINGWAVE_DB:-dev}"

echo "Querying RisingWave streaming source and materialized views..."

QUERY="
SELECT count(*) FROM mv_error_spikes_5m;
SELECT count(*) FROM mv_network_p95_5m;
"

if command -v psql >/dev/null 2>&1; then
    psql -h "${RW_HOST}" -p "${RW_PORT}" -U "${RW_USER}" -d "${RW_DB}" -c "${QUERY}"
else
    docker exec -i datastack-postgres psql -h risingwave -p 4566 -U "${RW_USER}" -d "${RW_DB}" -c "${QUERY}"
fi
echo "✓ RisingWave telemetry views verified successfully."
