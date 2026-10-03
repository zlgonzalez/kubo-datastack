#!/usr/bin/env bash
# ==============================================================================
# scripts/test_reconciliation.sh: Generic Multi-Table Reconciliation Test
# Dynamically reconciles row counts across all tables registered in CDC
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [ -f "${ROOT_DIR}/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    source "${ROOT_DIR}/.env"
    set +a
fi

POSTGRES_USER="${POSTGRES_USER:-postgres}"
POSTGRES_PASSWORD="${POSTGRES_PASSWORD:-postgres}"
POSTGRES_DB="${POSTGRES_DB:-oltp}"

echo "=================================================================="
echo " Starting Generic Multi-Table CDC Reconciliation Test"
echo "=================================================================="

# Helper: query postgres
query_postgres() {
    local sql="$1"
    docker compose exec -T postgres env PGPASSWORD="${POSTGRES_PASSWORD}" \
        psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -t -A -c "${sql}"
}

# Helper: query risingwave
query_risingwave() {
    local sql="$1"
    docker compose exec -T postgres \
        psql -h risingwave -p 4566 -U root -d dev -t -A -c "${sql}"
}

# 1. Discover all tables in pg_cdc_publication (schema + table)
TABLES=$(query_postgres "
    SELECT n.nspname || '|' || c.relname
    FROM pg_publication_rel pr
    JOIN pg_class c ON c.oid = pr.prrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_publication p ON p.oid = pr.prpubid
    WHERE p.pubname = 'pg_cdc_publication'
    ORDER BY n.nspname, c.relname;
")

if [ -z "${TABLES}" ]; then
    echo "⚠️  No tables currently registered in pg_cdc_publication."
    echo "   Register tables first using 'make register-table TABLE=<name>' or 'make seed-example'."
    exit 0
fi

FAILED_TABLES=0
TOTAL_TABLES=0

for entry in ${TABLES}; do
    schema=$(echo "${entry}" | cut -d'|' -f1)
    tbl=$(echo "${entry}" | cut -d'|' -f2)
    TOTAL_TABLES=$((TOTAL_TABLES + 1))

    if [ "${schema}" = "public" ]; then
        rw_source="${tbl}_source"
    else
        rw_source="${schema}_${tbl}_source"
    fi

    echo "Checking Table: '${schema}.${tbl}'..."
    PG_COUNT=$(query_postgres "SELECT COUNT(*) FROM \"${schema}\".\"${tbl}\";")
    
    # Check if RisingWave source table exists
    RW_EXISTS=$(query_risingwave "SELECT count(*) FROM information_schema.tables WHERE table_name = '${rw_source}';")
    if [ "${RW_EXISTS}" -eq "0" ]; then
        echo "  ❌ FAILED: RisingWave source table '${rw_source}' does not exist!"
        FAILED_TABLES=$((FAILED_TABLES + 1))
        continue
    fi

    # Wait for CDC streaming convergence (up to 15s)
    RECONCILED=false
    RW_COUNT=0
    for attempt in $(seq 1 15); do
        RW_COUNT=$(query_risingwave "SELECT COUNT(*) FROM ${rw_source};")
        if [ "${PG_COUNT}" -eq "${RW_COUNT}" ]; then
            RECONCILED=true
            break
        fi
        sleep 1
    done

    echo "  PostgreSQL (${schema}.${tbl}): ${PG_COUNT} rows | RisingWave (${rw_source}): ${RW_COUNT} rows"

    if [ "${RECONCILED}" = true ]; then
        echo "  ✓ '${schema}.${tbl}' reconciled perfectly (${PG_COUNT} rows)."
    else
        echo "  ❌ MISMATCH: PostgreSQL has ${PG_COUNT} rows, RisingWave has ${RW_COUNT} rows (timed out after 15s)!"
        FAILED_TABLES=$((FAILED_TABLES + 1))
    fi
done

echo "=================================================================="
if [ "${FAILED_TABLES}" -eq 0 ]; then
    echo " ✓ ALL ${TOTAL_TABLES} TABLES RECONCILED WITH 100% DATA CONSISTENCY!"
    echo "=================================================================="
    exit 0
else
    echo " ❌ RECONCILIATION FAILED for ${FAILED_TABLES} of ${TOTAL_TABLES} tables."
    echo "=================================================================="
    exit 1
fi
