# Tasks: Generic Pipeline Management for Postgres CDC to Iceberg on S3

**Input**: Design documents from `/specs/001-postgres-iceberg-cdc/`  
**Prerequisites**: plan.md (required), spec.md (required), research.md, data-model.md, contracts/

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (e.g., US1, US2, US3)
- Include exact file paths in descriptions

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Establish generic directory layout and base publication setup

- [x] T001 Create `examples/ecommerce` directory for test data fixtures per plan.md
- [x] T002 [P] Create generic base infrastructure SQL script with CDC publication setup in `sql/00_init_cdc_infrastructure.sql`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core schema introspection and DDL generator engine

**⚠️ CRITICAL**: Must be completed before user story CLI commands can be implemented.

- [x] T003 Implement PostgreSQL-to-RisingWave and Iceberg type mapping engine in `scripts/manage_pipeline.py`
- [x] T004 [P] Implement PostgreSQL schema introspection logic querying `information_schema` and primary keys in `scripts/manage_pipeline.py`
- [x] T005 Implement dynamic RisingWave CDC source and Iceberg sink DDL generation in `scripts/manage_pipeline.py`

**Checkpoint**: Foundational introspection and DDL generation ready.

---

## Phase 3: User Story 1 - Generic Application Table Management (Priority: P1) 🎯 MVP

**Goal**: Allow any external application using PostgreSQL to dynamically register its OLTP tables and stream them to Iceberg on S3 with zero hardcoded SQL.

**Independent Test**: Create an arbitrary test table in PostgreSQL, run `register-table`, and verify that RisingWave automatically captures changes and streams to Lakekeeper Iceberg catalog.

### Implementation for User Story 1

- [x] T006 [P] [US1] Implement `register-table` command in `scripts/manage_pipeline.py` enabling replica identity and creating RisingWave pipeline
- [x] T007 [P] [US1] Implement `sync-all` auto-discovery command in `scripts/manage_pipeline.py` to register all untracked tables in a schema
- [x] T008 [US1] Implement `list-tables` observability and `drop-table` deregistration commands in `scripts/manage_pipeline.py`
- [x] T009 [US1] Add pipeline management targets (`register-table`, `sync-all`, `list-tables`, `drop-table`) to `Makefile`
- [x] T010 [US1] Refactor `scripts/init_pipeline.sh` to initialize base infrastructure and invoke generic registration

**Checkpoint**: User Story 1 complete — applications can register arbitrary PostgreSQL tables dynamically.

---

## Phase 4: User Story 2 - Test Data Separation & Modular Example Workloads (Priority: P2)

**Goal**: Repurpose hardcoded application SQL into modular test data fixtures under `examples/ecommerce/` for verification and demonstration.

**Independent Test**: Execute `make seed-example`, verify tables are created in PostgreSQL, synchronized to RisingWave, and populated with test mutations.

### Implementation for User Story 2

- [x] T011 [P] [US2] Migrate e-commerce test schema to `examples/ecommerce/schema.sql`
- [x] T012 [P] [US2] Migrate transactional test mutations (inserts, updates, deletes) to `examples/ecommerce/seed.sql`
- [x] T013 [US2] Update `scripts/seed_data.sh` and add `make seed-example` target to `Makefile` to execute example test workload

**Checkpoint**: User Story 2 complete — test data is cleanly separated from generic infrastructure.

---

## Phase 5: User Story 3 - Health, Reconciliation & Observability for Generic Pipelines (Priority: P3)

**Goal**: Provide dynamic verification, health auditing, and multi-table compaction across any registered tables.

**Independent Test**: Run `make test` and `make compact` across multiple dynamically registered tables; verify all tables reconcile and compact without error.

### Implementation for User Story 3

- [x] T014 [P] [US3] Update `scripts/test_reconciliation.sh` to dynamically reconcile all registered tables between PostgreSQL and RisingWave
- [x] T015 [US3] Update `scripts/check_health.sh` to display all dynamically registered sources and Iceberg sinks
- [x] T016 [US3] Update compactor script `scripts/run_compaction.sh` to dynamically discover and compact all active Iceberg sinks

**Checkpoint**: User Story 3 complete — health, reconciliation, and compaction operate generically across all tables.

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Documentation updates and CLI contract verification

- [x] T017 [P] Update `README.md` with generic table registration guide, Makefile shortcuts, and example workload walkthrough
- [x] T018 [P] Verify `contracts/generic-pipeline-manager-cli.md` against CLI implementation

---

## Dependencies & Execution Order

```mermaid
flowchart TD
    Setup["Phase 1: Setup (T001-T002)"] --> Foundation["Phase 2: Foundation (T003-T005)"]
    Foundation --> US1["Phase 3: US1 - Generic Table Management (T006-T010)"]
    US1 --> US2["Phase 4: US2 - Test Data Separation (T011-T013)"]
    US1 --> US3["Phase 5: US3 - Generic Health & Reconciliation (T014-T016)"]
    US2 --> Polish["Phase 6: Polish & Documentation (T017-T018)"]
    US3 --> Polish
```

### Story Dependencies
- **US1 (Generic Table Management)**: Core MVP. Enables dynamic pipeline creation for any table.
- **US2 (Test Data Separation)**: Depends on US1. Uses generic manager to register e-commerce example tables.
- **US3 (Generic Reconciliation & Compaction)**: Depends on US1. Audits and compacts dynamically registered tables.
