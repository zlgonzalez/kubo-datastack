# ==============================================================================
# Makefile: Generic Data Stack (PostgreSQL CDC -> RisingWave -> Iceberg / Lakekeeper)
# ==============================================================================

SHELL := /bin/bash
.DEFAULT_GOAL := help

# Environment files
ENV_LOCAL := .env
ENV_CLOUD := .env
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

.PHONY: down
down: ## Stop local data stack
	@echo "Stopping local data stack..."
	docker compose -f docker-compose.yml down

.PHONY: up-cloud
up-cloud: ## Start cloud data stack (omits MinIO, connects to native S3)
	@echo "Starting cloud data stack..."
	docker compose --env-file $(ENV_CLOUD) -f docker-compose.cloud.yml up -d
	@docker compose -f docker-compose.cloud.yml ps

.PHONY: down-cloud
down-cloud: ## Stop cloud data stack
	@echo "Stopping cloud data stack..."
	docker compose -f docker-compose.cloud.yml down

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
sync-all: ## Auto-discover and register all candidate application tables
	@python3 scripts/manage_pipeline.py sync-all --schema $(SCHEMA)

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

.PHONY: logs
logs: ## Tail stack logs
	docker compose logs -f --tail=100

.PHONY: clean
clean: ## Stop containers and remove local volumes
	@echo "Tearing down and cleaning local data volumes..."
	docker compose -f docker-compose.yml down -v --remove-orphans
	docker compose -f docker-compose.cloud.yml down -v --remove-orphans 2>/dev/null || true
