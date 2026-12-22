#!/usr/bin/env bash
# ==============================================================================
# scripts/seed_data.sh: Apply E-Commerce Example Schema & Seed Mutations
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

echo "=== [1/3] Applying Example E-Commerce Schema ==="
docker compose exec -T postgres env PGPASSWORD="${POSTGRES_PASSWORD}" \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" < "${ROOT_DIR}/examples/ecommerce/schema.sql"
echo "✓ Schema applied (customers, orders, order_items)."

echo "=== [2/3] Synchronizing RisingWave CDC Sources & Iceberg Sinks ==="
python3 "${SCRIPT_DIR}/manage_pipeline.py" sync-all --allowlist public.customers,public.orders,public.order_items

echo "=== [3/3] Seeding Transactional Mutations (Inserts, Updates, Deletes) ==="
docker compose exec -T postgres env PGPASSWORD="${POSTGRES_PASSWORD}" \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" < "${ROOT_DIR}/examples/ecommerce/seed.sql"
echo "✓ Test mutations seeded successfully."

echo -e "\n=== Current Row Counts in PostgreSQL ==="
docker compose exec -T postgres env PGPASSWORD="${POSTGRES_PASSWORD}" \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -c "
        SELECT 'customers' AS table, count(*) FROM customers
        UNION ALL
        SELECT 'orders' AS table, count(*) FROM orders
        UNION ALL
        SELECT 'order_items' AS table, count(*) FROM order_items;
    "
