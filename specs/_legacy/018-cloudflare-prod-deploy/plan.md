# Implementation Plan: Production DataStack GHCR Publishing & Unified VPS Operations

**Branch**: `018-cloudflare-prod-deploy` | **Date**: 2026-12-30 | **Spec**: [spec.md](./spec.md)  
**Companion Master Plan**: `elderly-microservices/specs/018-cloudflare-prod-deploy/plan.md`

## Summary

Add a Trivy-gated GitHub Actions workflow publishing private `linux/amd64` GHCR images for `kubo-datastack-postgres:16-age`, `kubo-datastack-backup:prod`, and `kubo-datastack-compactor:prod`, update `docker-compose.prod.yml` to default to those configurable GHCR image refs with Docker `json-file` log rotation (`10m` × 3 files) while preserving `<=512M` RAM and zero host ports, and update `.env.prod.example` for `kubonorth.com`.

## Technical Context

- **CI/CD**: GitHub Actions (`.github/workflows/publish-ghcr.yml`) using `docker/build-push-action`, `aquasecurity/trivy-action`, and `make lint-security`.
- **Runtime**: Docker Compose v2 (`docker-compose.prod.yml`), PostgreSQL 16 + Apache AGE (`docker/postgres/Dockerfile`), `age` backup image (`docker/backup/Dockerfile`), LanceDB compactor (`docker/compactor/Dockerfile`).
- **Constraints**: Zero host ports, TLS `hostssl` + `scram-sha-256`, least-privilege roles (`migrator`, `api_app`, `agents_app`, `context_engine_rw`, `context_engine_ro`), `postgres` <= `512M`, `backup` and `lancedb-compactor` in `profiles: ["ops"]` with `restart: "no"`.

## Planned File Changes

- `.github/workflows/publish-ghcr.yml` — Lint + security invariants + build/Trivy-scan/push 3 private `linux/amd64` GHCR images (`sha-<short>` + `16-age`/`prod`).
- `docker-compose.prod.yml` — Parameterize `image:` via `${KUBO_POSTGRES_IMAGE:-ghcr.io/zlgonzalez/kubo-datastack-postgres:16-age}`, `${KUBO_BACKUP_IMAGE:-ghcr.io/zlgonzalez/kubo-datastack-backup:prod}`, `${KUBO_COMPACTOR_IMAGE:-ghcr.io/zlgonzalez/kubo-datastack-compactor:prod}`; add `logging: { driver: json-file, options: { max-size: "10m", max-file: "3" } }` to all 3 services.
- `.env.prod.example` — Document optional `KUBO_POSTGRES_IMAGE`, `KUBO_BACKUP_IMAGE`, `KUBO_COMPACTOR_IMAGE` overrides and `kubonorth.com` R2 bucket notes.

## Verification

- `make lint-security` passes (0 regressions).
- `docker compose --env-file .env.prod.example -f docker-compose.prod.yml config` validates cleanly with zero host ports and log rotation on all 3 services.
