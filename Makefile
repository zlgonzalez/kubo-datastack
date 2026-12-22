# ==============================================================================
# Makefile: Generic Data Stack (PostgreSQL CDC -> RisingWave -> Iceberg / Lakekeeper)
# ==============================================================================

SHELL := /bin/bash
.DEFAULT_GOAL := help

# Environment files
ENV_LOCAL := .env
ENV_CLOUD := .env
ENV_PROD := .env.prod
SCHEMA ?= all

.PHONY: help
help: ## Show available commands
	@echo "=================================================================="
	@echo "  Generic Data Stack: Postgres CDC -> RisingWave -> Iceberg (S3)  "
	@echo "=================================================================="
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z_-]+:.*?## / {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

.PHONY: env
env: ## Ensure local .env file exists
	@if [ ! -f .env ]; then \
		echo "Creating .env from .env.example..."; \
		cp .env.example .env; \
	fi

.PHONY: up
up: env ## Start local full stack with MinIO emulation
	@echo "Starting local data stack with MinIO, Lakekeeper, Postgres, and RisingWave..."
	docker compose --env-file $(ENV_LOCAL) -f docker-compose.yml up -d
	@echo "Waiting for services to become healthy..."
	@docker compose ps
	@echo "Ensuring Lakekeeper warehouse (browser-reachable S3 endpoint for UI previews)..."
	@python3 scripts/manage_pipeline.py ensure-warehouse || true
	@echo "Ensuring managed LanceDB storage..."
	@if python3 -c "import lancedb, pyarrow" >/dev/null 2>&1; then \
		python3 scripts/manage_lancedb.py ensure-storage || true; \
	else \
		docker compose exec -T compactor python3 /scripts/manage_lancedb.py ensure-storage || true; \
	fi

.PHONY: down
down: ## Stop local data stack
	@echo "Stopping local data stack..."
	docker compose -f docker-compose.yml down

.PHONY: up-cloud
up-cloud: ## Start cloud data stack (omits MinIO, connects to native S3)
	@echo "Starting cloud data stack..."
	docker compose --env-file $(ENV_CLOUD) -f docker-compose.cloud.yml up -d
	@docker compose --env-file $(ENV_CLOUD) -f docker-compose.cloud.yml ps

.PHONY: down-cloud
down-cloud: ## Stop cloud data stack
	@echo "Stopping cloud data stack..."
	docker compose --env-file $(ENV_CLOUD) -f docker-compose.cloud.yml down

.PHONY: up-prod
up-prod: ## Start Day-1 minimal production profile (<=512MB Postgres, internal network, TLS)
	@echo "Starting Day-1 minimal production profile..."
	docker compose --env-file $(ENV_PROD) -f docker-compose.prod.yml up -d
	@docker compose --env-file $(ENV_PROD) -f docker-compose.prod.yml ps

.PHONY: down-prod
down-prod: ## Stop Day-1 production profile
	@echo "Stopping Day-1 production profile..."
	docker compose --env-file $(ENV_PROD) -f docker-compose.prod.yml down

.PHONY: prod-backup
prod-backup: ## Run one-shot encrypted PostgreSQL backup to Cloudflare R2 (kubo-backups)
	docker compose --env-file $(ENV_PROD) -f docker-compose.prod.yml --profile ops run --rm backup

.PHONY: prod-verify-restore
prod-verify-restore: ## Download, decrypt, and verify restore of latest R2 backup
	@bash -euo pipefail -c 'if [ -f "$(ENV_PROD)" ]; then set -a; source "$(ENV_PROD)"; set +a; fi; ./scripts/verify_restore.sh'

.PHONY: prod-lancedb-compact
prod-lancedb-compact: ## Run one-shot daily LanceDB compaction on Cloudflare R2 (kubo-lancedb)
	docker compose --env-file $(ENV_PROD) -f docker-compose.prod.yml --profile ops run --rm lancedb-compactor

.PHONY: prod-sync-roles
prod-sync-roles: ## Idempotently sync/rotate Day-1 least-privilege PostgreSQL roles
	./scripts/sync_prod_roles.sh

.PHONY: test-prod
test-prod: ## Run Day-1 production profile integration verification (TLS, roles, memory, wal_level)
	./scripts/test_prod_profile.sh

.PHONY: lint-security
lint-security: ## Run static security invariants and Python unit/contract tests
	./scripts/check_security_invariants.sh
	python3 -m unittest discover -s tests -v

.PHONY: init
init: ## Initialize PostgreSQL CDC base publication infrastructure
	@echo "Initializing CDC pipeline..."
	chmod +x scripts/*.sh scripts/*.py 2>/dev/null || true
	./scripts/init_pipeline.sh

.PHONY: register-table
register-table: ## Register arbitrary table into CDC -> Iceberg pipeline (Usage: make register-table TABLE=products)
	@if [ -z "$(TABLE)" ]; then \
		echo "ERROR: TABLE is required. Usage: make register-table TABLE=<table_name>"; \
		exit 1; \
	fi
	@python3 scripts/manage_pipeline.py register-table --table $(TABLE)

.PHONY: sync-all
sync-all: ## Register allowlisted non-PHI tables (Usage: make sync-all ALLOWLIST=schema.table,... or local dev)
	@if [ -n "$(ALLOWLIST)" ]; then \
		python3 scripts/manage_pipeline.py sync-all --allowlist "$(ALLOWLIST)"; \
	elif [ -n "$${CDC_TABLE_ALLOWLIST:-}" ] || [ -n "$${CDC_ALLOWLIST_FILE:-}" ]; then \
		python3 scripts/manage_pipeline.py sync-all; \
	else \
		python3 scripts/manage_pipeline.py sync-all --schema "$(SCHEMA)" --allow-all-schemas; \
	fi

.PHONY: list-tables
list-tables: ## List registered tables and replication status across stack
	@python3 scripts/manage_pipeline.py list-tables --schema $(SCHEMA)

.PHONY: drop-table
drop-table: ## Deregister a table from CDC and Iceberg (Usage: make drop-table TABLE=products)
	@if [ -z "$(TABLE)" ]; then \
		echo "ERROR: TABLE is required. Usage: make drop-table TABLE=<table_name>"; \
		exit 1; \
	fi
	@python3 scripts/manage_pipeline.py drop-table --table $(TABLE)

.PHONY: seed-example
seed-example: ## Apply e-commerce test schema and seed transactional mutations
	@echo "Applying e-commerce example workload..."
	./scripts/seed_data.sh

.PHONY: compact
compact: ## Trigger Iceberg table compaction across all active sinks
	@echo "Executing Iceberg compaction..."
	./scripts/run_compaction.sh $(TABLE)

.PHONY: status
status: ## Check health and replication status across stack components
	@./scripts/check_health.sh

.PHONY: test
test: init seed-example ## Run end-to-end multi-table row reconciliation test
	@echo "Running end-to-end data reconciliation test..."
	./scripts/test_reconciliation.sh

.PHONY: lancedb-ensure
lancedb-ensure: ## Idempotently provision and verify managed LanceDB storage
	@if python3 -c "import lancedb, pyarrow" >/dev/null 2>&1; then \
		python3 scripts/manage_lancedb.py ensure-storage; \
	else \
		docker compose exec -T compactor python3 /scripts/manage_lancedb.py ensure-storage; \
	fi

.PHONY: lancedb-list
lancedb-list: ## List managed LanceDB tables with row counts and index status
	@if python3 -c "import lancedb, pyarrow" >/dev/null 2>&1; then \
		python3 scripts/manage_lancedb.py list-tables; \
	else \
		docker compose exec -T compactor python3 /scripts/manage_lancedb.py list-tables; \
	fi

.PHONY: lancedb-create
lancedb-create: ## Create managed LanceDB table from JSON schema (Usage: make lancedb-create SCHEMA=examples/lancedb/sample_documents.schema.json)
	@if [ -z "$(SCHEMA)" ] || [ "$(SCHEMA)" = "all" ]; then \
		echo "ERROR: SCHEMA path is required. Usage: make lancedb-create SCHEMA=examples/lancedb/sample_documents.schema.json"; \
		exit 1; \
	fi
	@if python3 -c "import lancedb, pyarrow" >/dev/null 2>&1; then \
		python3 scripts/manage_lancedb.py create-table --schema $(SCHEMA); \
	else \
		SCHEMA_PATH="$(SCHEMA)"; \
		case "$${SCHEMA_PATH}" in examples/*) SCHEMA_PATH="/$${SCHEMA_PATH}" ;; esac; \
		docker compose exec -T compactor python3 /scripts/manage_lancedb.py create-table --schema "$${SCHEMA_PATH}"; \
	fi

.PHONY: lancedb-inspect
lancedb-inspect: ## Inspect managed LanceDB table schema and indexes (Usage: make lancedb-inspect TABLE=my_table)
	@if [ -z "$(TABLE)" ]; then \
		echo "ERROR: TABLE is required. Usage: make lancedb-inspect TABLE=<table_name>"; \
		exit 1; \
	fi
	@if python3 -c "import lancedb, pyarrow" >/dev/null 2>&1; then \
		python3 scripts/manage_lancedb.py inspect-table --table $(TABLE); \
	else \
		docker compose exec -T compactor python3 /scripts/manage_lancedb.py inspect-table --table $(TABLE); \
	fi

.PHONY: lancedb-compact
lancedb-compact: ## Compact managed LanceDB tables and prune old versions (Optional: TABLE=my_table)
	@if python3 -c "import lancedb, pyarrow" >/dev/null 2>&1; then \
		if [ -n "$(TABLE)" ]; then python3 scripts/manage_lancedb.py compact-table --table $(TABLE); else python3 scripts/manage_lancedb.py compact-table; fi; \
	else \
		if [ -n "$(TABLE)" ]; then docker compose exec -T compactor python3 /scripts/manage_lancedb.py compact-table --table $(TABLE); else docker compose exec -T compactor python3 /scripts/manage_lancedb.py compact-table; fi; \
	fi

.PHONY: lancedb-drop
lancedb-drop: ## Drop a managed LanceDB table (Usage: make lancedb-drop TABLE=my_table)
	@if [ -z "$(TABLE)" ]; then \
		echo "ERROR: TABLE is required. Usage: make lancedb-drop TABLE=<table_name>"; \
		exit 1; \
	fi
	@if python3 -c "import lancedb, pyarrow" >/dev/null 2>&1; then \
		python3 scripts/manage_lancedb.py drop-table --table $(TABLE); \
	else \
		docker compose exec -T compactor python3 /scripts/manage_lancedb.py drop-table --table $(TABLE); \
	fi

.PHONY: test-lancedb
test-lancedb: ## Run end-to-end LanceDB lifecycle, hybrid search, and compaction test
	@echo "Running end-to-end LanceDB verification test..."
	./scripts/test_lancedb.sh

.PHONY: context-engine-init
context-engine-init: ## Initialize Context Engine database, Apache AGE graph, and read-only role
	@echo "Initializing Context Engine database and Apache AGE..."
	docker exec -i datastack-postgres bash /docker-entrypoint-initdb.d/02-init-context-engine.sh

.PHONY: context-engine-status
context-engine-status: ## Check Apache AGE, extensions, and Context Engine readiness
	./scripts/check_context_engine.sh

.PHONY: test-age
test-age: context-engine-status ## Smoke-test PostgreSQL 16 + Apache AGE + read-only role enforcement

.PHONY: logs
logs: ## Tail stack logs
	docker compose logs -f --tail=100

.PHONY: clean
clean: ## Stop containers and remove local volumes
	@echo "Tearing down and cleaning local data volumes..."
	docker compose -f docker-compose.yml down -v --remove-orphans
	docker compose -f docker-compose.cloud.yml down -v --remove-orphans 2>/dev/null || true
