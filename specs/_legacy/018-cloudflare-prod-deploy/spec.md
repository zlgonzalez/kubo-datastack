# Feature Specification: Production DataStack GHCR Publishing & Unified VPS Operations

**Feature Branch**: `018-cloudflare-prod-deploy`  
**Created**: 2026-12-30  
**Status**: Draft  
**Input**: Companion specification to `elderly-microservices/specs/018-cloudflare-prod-deploy/spec.md` for `kubo-datastack` (authoritative PostgreSQL 16 + Apache AGE database, GHCR image publishing, log rotation, and R2 backup/compaction contracts for `kubonorth.com`).

## User Scenarios & Testing *(mandatory)*

### User Story 1 - CI publishes hardened GHCR images for Postgres+AGE, encrypted backup, and LanceDB compactor (Priority: P1)

Whenever changes merge to `main` (or on manual dispatch), GitHub Actions validates `kubo-datastack` security invariants and unit tests, builds `linux/amd64` images for PostgreSQL 16 + Apache AGE, the encrypted R2 backup runner, and the LanceDB R2 compactor, scans them with Trivy, and pushes pinned tags to GHCR so the 4 GB VPS pulls prebuilt images without compiling Apache AGE on-host.

**Why this priority**: Compiling Apache AGE from source on a 4 GB production VPS risks OOM/CPU starvation during releases; prebuilt GHCR images make deploys fast, repeatable, and rollback-safe.

**Independent Test**: Run `make lint-security`, build all three Dockerfiles for `linux/amd64`, scan with Trivy, and verify GHCR workflow tags `ghcr.io/zlgonzalez/kubo-datastack-postgres:16-age`, `kubo-datastack-backup:prod`, and `kubo-datastack-compactor:prod` (plus `sha-<short>` tags).

**Acceptance Scenarios**:

1. **Given** a push to `main` or manual dispatch, **When** the GHCR publish workflow runs, **Then** `make lint-security` and Trivy HIGH/CRITICAL scans pass before pushing all three `linux/amd64` images to GHCR.
2. **Given** a failing security invariant or Trivy finding, **When** the workflow runs, **Then** no image is published to GHCR.

---

### User Story 2 - Authoritative production Postgres runs with bounded logs and supports pre-migration backups & daily compaction (Priority: P1)

`kubo-datastack/docker-compose.prod.yml` serves as the single authoritative PostgreSQL 16 + Apache AGE database on external network `kubo_internal` for `elderly-microservices` and `kubo-agents`, pulls pinned GHCR images by default, enforces bounded Docker log rotation (`10m` × 3 files), and exposes clean one-shot `backup` and `lancedb-compactor` ops jobs for both `deploy_vps.sh` pre-migration backups and scheduled cron runs.

**Why this priority**: Guarantees database isolation (zero host ports, TLS required, least-privilege roles), disk-safe logging, and zero-idle-RAM R2 maintenance jobs.

**Independent Test**: Validate `docker compose -f docker-compose.prod.yml config`, confirm zero published host ports, `<=512M` memory limit on `postgres`, `json-file` log rotation on all 3 services, and confirm `backup` and `lancedb-compactor` remain under `profiles: ["ops"]` with `restart: "no"`.

**Acceptance Scenarios**:

1. **Given** `docker-compose.prod.yml` with `.env.prod` configured, **When** `make up-prod` runs, **Then** `postgres` pulls the configured GHCR image (defaulting to `ghcr.io/zlgonzalez/kubo-datastack-postgres:16-age`), enforces TLS + `scram-sha-256` + least-privilege roles (`migrator`, `api_app`, `agents_app`), exposes zero host ports, and caps logs at `10m` × 3 files.
2. **Given** `deploy_vps.sh` invoking a pre-migration backup or nightly cron at 02:30 UTC, **When** the `backup` ops profile executes, **Then** `oltp` and `context_engine` are dumped, encrypted with the off-host `age` public key, and uploaded to Cloudflare R2 `kubo-backups` with 14-day retention.
3. **Given** daily cron at 03:30 UTC, **When** the `lancedb-compactor` ops profile executes, **Then** it compacts `s3://kubo-lancedb` over HTTPS (`LANCEDB_ALLOW_HTTP=false`) and exits with `0 MB` idle VPS memory.

---

### Edge Cases

- If `POSTGRES_TLS_CERT_DIR` lacks `server.crt`/`server.key` or has incorrect permissions, `postgres` fails closed instead of silently falling back to plaintext connections.
- If `BACKUP_AGE_RECIPIENT` is missing or invalid, `backup` fails closed and never uploads an unencrypted dump to R2.
- If `KUBO_INTERNAL_NETWORK` already exists before `make up-prod`, compose attaches cleanly without failing.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: `kubo-datastack` MUST provide a GitHub Actions workflow publishing `linux/amd64` images `ghcr.io/zlgonzalez/kubo-datastack-postgres:16-age`, `ghcr.io/zlgonzalez/kubo-datastack-backup:prod`, and `ghcr.io/zlgonzalez/kubo-datastack-compactor:prod` (plus `sha-<short>` tags) on `main` push and `workflow_dispatch`, gated by `make lint-security` and Trivy HIGH/CRITICAL scanning.
- **FR-002**: `kubo-datastack/docker-compose.prod.yml` MUST default each service's `image:` to its configurable GHCR reference (`KUBO_POSTGRES_IMAGE`, `KUBO_BACKUP_IMAGE`, `KUBO_COMPACTOR_IMAGE`) while preserving `build:` support for local builds.
- **FR-003**: `kubo-datastack/docker-compose.prod.yml` MUST enforce Docker `json-file` log rotation (`max-size: "10m"`, `max-file: "3"`) on `postgres`, `backup`, and `lancedb-compactor`, preserve `<=512M` RAM on `postgres`, expose zero host ports, and keep `backup` and `lancedb-compactor` in `profiles: ["ops"]` with `restart: "no"`.
- **FR-004**: `kubo-datastack/.env.prod.example` MUST document GHCR image tag variables and Cloudflare R2 endpoint/bucket templates (`kubo-backups`, `kubo-lancedb`) consistent with `kubonorth.com` production deployment.

### Key Entities

- **DataStack Container Images**: Versioned GHCR artifacts for `postgres-age`, `backup`, and `lancedb-compactor`.
- **Encrypted Backup Artifact**: `age`-encrypted PostgreSQL dump stored in Cloudflare R2 `kubo-backups` with 14-day retention.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: All three `kubo-datastack` production images build, pass security checks and Trivy scans, and publish to GHCR cleanly on `main`.
- **SC-002**: `postgres` stays within `512 MB` RAM with zero public ports and bounded `30 MB` max container logs; `backup` and `lancedb-compactor` consume `0 MB` idle RAM.
- **SC-003**: Existing `make lint-security` and `test_prod_profile.sh` verification suites continue to pass 100%.

## Assumptions

- Target VPS architecture is `linux/amd64` (AWS Lightsail `us-west-2`, Ubuntu 24.04 LTS).
- Phase-2 RisingWave/Lakekeeper/Iceberg analytics remain deferred out of `docker-compose.prod.yml`.
