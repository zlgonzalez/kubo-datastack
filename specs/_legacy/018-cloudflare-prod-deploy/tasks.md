# Tasks: Production DataStack GHCR Publishing & Unified VPS Operations

**Input**: `specs/018-cloudflare-prod-deploy/spec.md`, `specs/018-cloudflare-prod-deploy/plan.md`

## Phase 1: GHCR Publishing Workflow (US1)

- [X] T001 [P] [US1] Create `.github/workflows/publish-ghcr.yml` running `make lint-security`, building `linux/amd64` images (`docker/postgres`, `docker/backup`, `docker/compactor`), scanning with Trivy HIGH/CRITICAL, and pushing private GHCR tags (`kubo-datastack-postgres:16-age`, `kubo-datastack-backup:prod`, `kubo-datastack-compactor:prod` plus `sha-<short>`) (FR-001)

## Phase 2: Authoritative Compose & Env Alignment (US2)

- [X] T002 [US2] Update `docker-compose.prod.yml` to parameterize `image:` with GHCR defaults (`KUBO_POSTGRES_IMAGE`, `KUBO_BACKUP_IMAGE`, `KUBO_COMPACTOR_IMAGE`) and add `logging: { driver: json-file, options: { max-size: "10m", max-file: "3" } }` to `postgres`, `backup`, and `lancedb-compactor` while preserving `<=512M` RAM and zero host ports (FR-002, FR-003)
- [X] T003 [P] [US2] Update `.env.prod.example` with optional GHCR image overrides and `kubonorth.com` R2 notes (FR-004)

## Phase 3: Verification

- [X] T004 Run `make lint-security` and `docker compose --env-file .env.prod.example -f docker-compose.prod.yml config --quiet` to verify zero regressions and valid production compose config (SC-001–SC-003)

## Traceability Matrix

| Requirement | Tasks |
|---|---|
| FR-001 | T001 |
| FR-002 | T002 |
| FR-003 | T002, T004 |
| FR-004 | T003, T004 |
