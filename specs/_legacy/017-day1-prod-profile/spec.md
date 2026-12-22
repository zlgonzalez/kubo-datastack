# Feature Specification: Day-1 Cost-Optimized Production Profile & Phase-2 Analytics Hardening

**Feature Branch**: `017-day1-prod-profile`  
**Created**: 2026-12-21  
**Status**: Draft  
**Input**: User description: "Create a cost-optimized Day-1 production deployment profile for kubo-datastack targeting a single 4 GB VPS (Option B) while deferring RisingWave, Lakekeeper, and Iceberg analytics to Phase 2. Requirements: 1. Day-1 Production Profile (Minimal & Secure): Provide a production-ready PostgreSQL 16 setup tuned for a 4 GB shared VPS (<=512 MB RAM for Postgres), bound exclusively to an internal Docker network (never 0.0.0.0 on the host), with TLS enabled and least-privilege roles (separate roles for elderly-microservices, kubo-agents, and migrations — no superuser app connections); Disable logical replication (wal_level=logical) and REPLICA IDENTITY FULL in Day-1 mode to avoid unnecessary WAL disk bloat; Provide automated, encrypted nightly PostgreSQL backups to Cloudflare R2 with documented restore verification; Support Cloudflare R2 as the production object store for kubo-agents LanceDB (kubo-lancedb bucket) and run LanceDB compaction as a scheduled daily job rather than an always-on 512 MB container. 2. Phase-2 Deferred Analytics Hardening (Safety Guards): Ensure the deferred cloud analytics compose profile (RisingWave, Lakekeeper, Iceberg) cannot be accidentally launched insecurely: remove all hardcoded fallback encryption keys and SQL passwords, bind all internal ports to loopback/private network only, require explicit env secrets, switch CDC table sync from --schema all to an explicit non-PHI table allowlist, and honor RETENTION_DAYS during Iceberg snapshot expiration. 3. Container & CI Security: Run all custom containers as non-root users, pin image versions and Python dependencies, and add CI security/lint checks."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Deploy Minimal, Hardened Day-1 Production Database on a 4 GB VPS (Priority: P1)

A Platform Operator deploys `kubo-datastack` on a single 4 GB shared VPS for Day-1 production launch without launching the heavy Phase-2 analytics services (RisingWave, Lakekeeper, or Iceberg compactors). The operator starts the Day-1 production profile with explicit secrets and TLS configuration so that `elderly-microservices`, `kubo-agents`, and database migration jobs connect securely over an isolated private container network using separate least-privilege roles, while PostgreSQL stays within a 512 MB memory ceiling and avoids logical-replication WAL disk bloat.

**Why this priority**: This is the core Day-1 production launch blocker. Without a minimal, memory-bounded, network-isolated, TLS-protected, least-privilege database deployment, Kubo cannot safely launch on a cost-optimized 4 GB VPS.

**Independent Test**: Can be fully tested by starting the Day-1 production profile on a host with explicit production environment secrets, verifying that only the Day-1 database service runs (no RisingWave, Lakekeeper, or always-on compactor), confirming memory limit enforcement (<=512 MB), verifying no host `0.0.0.0` database port exposure, confirming TLS-only connections, confirming distinct least-privilege role boundaries for `elderly-microservices`, `kubo-agents`, and migrations (with no superuser application access), and verifying that logical replication and `REPLICA IDENTITY FULL` are disabled.

**Acceptance Scenarios**:

1. **Given** a Day-1 production environment configured with required secrets and TLS certificates, **When** the Platform Operator starts the Day-1 production profile, **Then** PostgreSQL 16 starts with a memory ceiling of at most 512 MB, binds exclusively to the internal private network with zero host `0.0.0.0` port bindings, and does not launch RisingWave, Lakekeeper, MinIO, or an always-on compactor service.
2. **Given** the Day-1 PostgreSQL instance is running, **When** `elderly-microservices`, `kubo-agents`, or the migration runner connects, **Then** encrypted (TLS) connections succeed under their respective least-privilege roles, unencrypted connections are rejected, and application roles cannot perform superuser or cross-service administrative actions.
3. **Given** the Day-1 PostgreSQL instance is running, **When** an operator inspects write-ahead logging and table replication settings, **Then** logical replication (`wal_level=logical`) is disabled (set to `replica`) and `REPLICA IDENTITY FULL` is not applied, preventing idle replication slot or full-row WAL bloat.
4. **Given** required database or role secrets are missing from the Day-1 environment configuration, **When** the Platform Operator attempts to start the Day-1 profile, **Then** startup fails fast with a clear error rather than falling back to default or empty credentials.

---

### User Story 2 - Automated Encrypted Nightly Backups & Verified Restore to Cloudflare R2 (Priority: P1)

A Platform Operator relies on automated, encrypted nightly PostgreSQL backups uploaded to Cloudflare R2 to protect production data on a single VPS against host failure or accidental corruption, and follows a documented restore verification procedure to prove backups are intact and recoverable.

**Why this priority**: Running a production database on a single VPS without encrypted off-host backups and a verified restore process creates unacceptable data-loss risk from Day 1.

**Independent Test**: Can be fully tested by triggering the nightly backup job against a populated Day-1 PostgreSQL instance targeting an R2-compatible bucket, verifying the uploaded backup artifact is encrypted (unreadable as plain SQL/archive without the decryption key), confirming backup retention pruning, and executing the documented restore verification runbook into a clean database instance to confirm full data recovery.

**Acceptance Scenarios**:

1. **Given** the Day-1 production database is running with valid R2 backup credentials and an encryption key configured, **When** the scheduled nightly backup job runs (or is invoked on demand), **Then** a consistent PostgreSQL backup is created, encrypted before upload, stored in the configured Cloudflare R2 backup bucket, and old backups beyond the configured retention period are pruned.
2. **Given** an encrypted backup object exists in Cloudflare R2, **When** an operator follows the documented restore verification procedure using the decryption key, **Then** the backup decrypts cleanly, restores into a verification target without errors, and matches the expected database schemas and row counts.
3. **Given** the backup encryption key or R2 credentials are missing or invalid, **When** the backup job executes, **Then** the job fails fast with a non-zero exit status and clear diagnostic output without uploading unencrypted data.

---

### User Story 3 - Production LanceDB on Cloudflare R2 with Scheduled Daily Compaction (Priority: P2)

A Platform Operator configures `kubo-agents` to store LanceDB vector and multimodal data directly in a dedicated Cloudflare R2 bucket (`kubo-lancedb`) and schedules LanceDB compaction as a short-lived daily job rather than keeping a 512 MB compactor container running continuously on the 4 GB VPS.

**Why this priority**: Keeping an idle 512 MB compactor container running all day wastes 12.5% of a 4 GB VPS; switching to a daily one-shot job preserves vector search performance and storage hygiene while freeing memory for production application services.

**Independent Test**: Can be fully tested by configuring the Day-1 production environment with the `kubo-lancedb` R2 bucket settings, running the on-demand/daily scheduled LanceDB compaction job once, verifying it compacts fragments and prunes old versions in R2, and confirming the job container exits cleanly afterward with zero persistent idle memory footprint.

**Acceptance Scenarios**:

1. **Given** `kubo-agents` is configured with the Day-1 production Cloudflare R2 contract targeting the `kubo-lancedb` bucket over HTTPS, **When** the daily LanceDB compaction job runs, **Then** it connects to `kubo-lancedb`, compacts eligible LanceDB tables, prunes versions older than the configured retention period, and exits cleanly so no background compactor daemon remains resident in memory.
2. **Given** the `kubo-lancedb` bucket is configured alongside any future analytics bucket, **When** storage validation runs, **Then** bucket isolation is enforced so LanceDB compaction never targets the Iceberg warehouse or PostgreSQL backup bucket.

---

### User Story 4 - Harden Deferred Phase-2 Cloud Analytics Profile Against Insecure Launch (Priority: P2)

A Platform Operator keeps the Phase-2 cloud analytics stack (RisingWave, Lakekeeper, Apache Iceberg) available in the repository for future activation, confident that it cannot be accidentally started with insecure defaults, exposed public ports, hardcoded secrets, overly broad PHI table ingestion, or ignored Iceberg snapshot retention settings.

**Why this priority**: Even though Phase-2 analytics is deferred on Day 1, leaving insecure defaults, hardcoded passwords/keys, `0.0.0.0` port bindings, and `--schema all` CDC sync in the repository creates a high-severity security and compliance hazard if anyone enables the cloud profile prematurely.

**Independent Test**: Can be fully tested by inspecting and validating the Phase-2 cloud analytics configuration and scripts: confirming startup fails when required secrets are unset, confirming zero hardcoded fallback encryption keys or SQL passwords remain, confirming all internal ports bind only to loopback or private networks, confirming CDC sync rejects `--schema all` in favor of an explicit non-PHI table allowlist, and confirming Iceberg snapshot expiration preserves snapshots newer than `RETENTION_DAYS`.

**Acceptance Scenarios**:

1. **Given** the Phase-2 cloud analytics profile is invoked without explicitly setting the Lakekeeper encryption key, database role passwords, or object storage credentials, **When** configuration validation or container startup runs, **Then** startup fails immediately with an error naming the missing required secret(s) and never falls back to a hardcoded default value.
2. **Given** the Phase-2 cloud analytics profile is started with valid secrets, **When** network port bindings are inspected, **Then** every internal service port (PostgreSQL, Lakekeeper, RisingWave SQL, RisingWave dashboard) is bound exclusively to loopback (`127.0.0.1`) or an internal private network, never `0.0.0.0`.
3. **Given** an operator initializes or synchronizes the CDC pipeline in Phase-2 mode, **When** table registration runs, **Then** only tables explicitly listed in the configured non-PHI allowlist are registered for CDC replication; sensitive/PHI tables not on the allowlist are never automatically added via `--schema all`.
4. **Given** an Iceberg table has snapshots both older than and newer than `RETENTION_DAYS`, **When** Iceberg snapshot expiration runs, **Then** snapshots older than `now(UTC) - RETENTION_DAYS` are expired while snapshots within the `RETENTION_DAYS` window are retained.

---

### User Story 5 - Harden Custom Containers, Pin Dependencies, and Enforce CI Security/Lint Gates (Priority: P3)

A Platform Operator and Maintainer build and ship `kubo-datastack` with reproducible, least-privilege container images and automated CI security and lint checks so that privilege escalation, unpinned supply-chain drift, secret leaks, and shell/Python/container misconfigurations are caught before merge.

**Why this priority**: Non-root execution, pinned versions, and automated CI checks establish a repeatable security baseline across both Day-1 and Phase-2 profiles without blocking initial architecture design.

**Independent Test**: Can be fully tested by building all custom container images and verifying their runtime UID is non-root, verifying all base images and Python dependencies are explicitly version-pinned, and running the CI workflow checks locally or in GitHub Actions to verify lint and security gates pass on clean code and fail on intentional violations.

**Acceptance Scenarios**:

1. **Given** any custom container image defined in `kubo-datastack` (e.g., PostgreSQL+AGE, compactor, backup runner, bucket initializer), **When** the container starts, **Then** its application/worker process runs as a non-root user rather than UID 0.
2. **Given** all container definitions and Python dependency manifests in the repository, **When** audited by automated checks, **Then** zero container images use mutable floating tags such as `:latest` and all Python packages specify exact pinned versions.
3. **Given** a pull request is opened against `kubo-datastack`, **When** the CI pipeline executes, **Then** automated security, secret-scanning, container linting, shell linting, Python linting, and compose validation checks run and block merge on any failure.

---

### Edge Cases

- **Missing or weak secrets at boot**: If any required secret (PostgreSQL superuser password, service role passwords, backup encryption key, R2 credentials, or Phase-2 Lakekeeper encryption key) is empty or unset, startup or initialization MUST fail immediately rather than silently using an empty or hardcoded fallback value.
- **Role provisioning idempotency and password rotation**: Re-running database initialization or role-sync scripts against an existing PostgreSQL data volume MUST NOT fail on already-existing roles or databases, and MUST support rotating least-privilege role passwords cleanly without re-creating the cluster.
- **Unencrypted connection attempt**: When a client attempts to connect to Day-1 PostgreSQL without TLS (`sslmode=disable`), PostgreSQL MUST reject the connection at authentication time.
- **Backup failure mid-upload or disk pressure**: If a nightly backup fails during dump, encryption, or R2 upload, temporary local dump artifacts MUST be cleaned up so the 4 GB VPS disk does not fill up, and the job MUST exit non-zero so monitoring alerts trigger.
- **Empty or invalid CDC allowlist in Phase 2**: If the Phase-2 CDC allowlist is empty, unset, or references a non-existent table or a table without a primary key, sync MUST fail or skip explicitly with a clear diagnostic rather than falling back to `--schema all`.
- **Iceberg snapshot expiration with `RETENTION_DAYS=0` or invalid values**: Invalid (negative or non-integer) `RETENTION_DAYS` MUST be rejected with a clear error; valid positive values MUST retain snapshots newer than the cutoff while keeping at least the current live snapshot.
- **Local development compatibility**: Hardening production and Phase-2 cloud profiles MUST NOT break existing localhost-only developer workflows and verification suites.

## Requirements *(mandatory)*

### Functional Requirements

#### Day-1 Production Profile (Minimal & Secure)

- **FR-001 (Day-1 Minimal Production Profile)**: The system MUST provide a dedicated Day-1 production deployment profile targeting a single 4 GB shared VPS that runs only Day-1 core services (PostgreSQL 16 + Apache AGE and scheduled maintenance/backup jobs) and omits RisingWave, Lakekeeper, Iceberg compactors, and local MinIO.
- **FR-002 (PostgreSQL Memory & VPS Tuning)**: In Day-1 production mode, PostgreSQL 16 MUST be configured with an enforced container memory limit of at most 512 MB and memory/connection tuning parameters appropriate for a 4 GB shared VPS so it operates reliably without OOM kills or starving co-located services.
- **FR-003 (Internal-Only Network Binding)**: In Day-1 production mode, PostgreSQL MUST bind exclusively to an internal Docker network shared with authorized sibling services and MUST NOT publish any port on host `0.0.0.0`.
- **FR-004 (Mandatory TLS for PostgreSQL)**: In Day-1 production mode, PostgreSQL MUST require TLS for all client connections and reject non-TLS (`hostnossl`) network connections.
- **FR-005 (Least-Privilege Service Roles)**: The Day-1 production database initialization MUST provision separate, non-superuser roles with distinct least-privilege permissions for `elderly-microservices`, `kubo-agents`, and database migrations, using explicitly provided environment secrets (zero hardcoded passwords in SQL or scripts). Application services MUST NOT connect as the PostgreSQL superuser.
- **FR-006 (Disable Logical Replication in Day-1 Mode)**: In Day-1 production mode, PostgreSQL MUST disable logical replication (`wal_level = replica`, with logical replication slots/senders disabled or minimized) and MUST NOT apply `REPLICA IDENTITY FULL` to application tables, eliminating unnecessary WAL retention and disk bloat until Phase 2 is enabled.
- **FR-007 (Automated Encrypted Nightly Backups to Cloudflare R2)**: The system MUST provide an automated nightly PostgreSQL backup job that produces a consistent compressed database backup, encrypts it client-side using an operator-supplied encryption key before transfer, and uploads the encrypted archive with an integrity checksum to Cloudflare R2 over HTTPS.
- **FR-019 (Backup Retention Pruning & Temporary File Cleanup)**: After a nightly backup upload succeeds, the backup job MUST prune remote backup archives older than the configured retention window (default 14 days), and MUST unconditionally delete temporary local backup artifacts on both success and failure to prevent VPS disk exhaustion.
- **FR-008 (Documented Restore Verification)**: The repository MUST include a clear, repeatable restore verification procedure (and helper command/script) enabling operators to download an encrypted backup from Cloudflare R2, decrypt it, restore it into an isolated verification database, and validate schema/data integrity.
- **FR-009 (Production Cloudflare R2 Contract for `kubo-agents` LanceDB)**: The Day-1 production profile and environment template MUST configure Cloudflare R2 (`kubo-lancedb` bucket, HTTPS-only, path-style/endpoint settings) as the production object store for `kubo-agents` LanceDB while enforcing bucket isolation from backup and future Iceberg buckets.
- **FR-010 (Scheduled Daily One-Shot LanceDB Compaction)**: In Day-1 production mode, LanceDB compaction MUST execute as a scheduled daily one-shot job (exiting immediately after compacting fragments and pruning old versions) rather than running an always-on 512 MB daemon container.

#### Phase-2 Deferred Analytics Hardening (Safety Guards)

- **FR-011 (Eliminate Hardcoded Fallback Secrets)**: The system MUST remove all hardcoded fallback encryption keys (including the default Lakekeeper encryption key) and all hardcoded SQL role passwords (including Context Engine role creation passwords) across cloud compose profiles, initialization SQL, and operational scripts.
- **FR-012 (Require Explicit Environment Secrets)**: Starting the Day-1 production profile or the deferred Phase-2 cloud analytics profile MUST fail fast if any required secret environment variable is unset or empty.
- **FR-013 (Private/Loopback-Only Port Bindings in Phase-2 Cloud Profile)**: All ports exposed by services in the deferred Phase-2 cloud analytics profile (PostgreSQL, Lakekeeper, RisingWave SQL, RisingWave dashboard) MUST bind exclusively to loopback (`127.0.0.1`) or remain internal-only on a private Docker network, never `0.0.0.0`.
- **FR-014 (Explicit Non-PHI CDC Table Allowlist)**: Phase-2 CDC pipeline synchronization MUST replace `--schema all` auto-ingestion with an explicit, operator-configured allowlist of approved non-PHI tables so that sensitive/PHI tables cannot be inadvertently replicated into RisingWave or Iceberg.
- **FR-015 (Honor `RETENTION_DAYS` in Iceberg Snapshot Expiration)**: Iceberg snapshot expiration MUST calculate the expiration cutoff using `RETENTION_DAYS` (`now(UTC) - RETENTION_DAYS`) instead of expiring all historical snapshots immediately, while always preserving the current live snapshot and rejecting invalid retention values.

#### Container & CI Security

- **FR-016 (Non-Root Custom Containers)**: Every custom container image in `kubo-datastack` MUST execute its runtime process as a non-root user (non-zero UID) with minimal filesystem permissions required for its task.
- **FR-017 (Pinned Container Image Versions)**: All container images across compose files and Dockerfiles MUST reference explicit, immutable version tags with zero `:latest` tags.
- **FR-020 (Pinned Python Dependencies)**: All Python packages installed in custom container images or scheduled maintenance workflows MUST be pinned to exact versions in a tracked requirements manifest.
- **FR-018 (Automated CI Security & Lint Gates)**: The repository MUST include automated CI checks that run on pull requests and main-branch pushes to validate compose configurations, lint shell scripts, Python code, and Dockerfiles, scan for hardcoded secrets, and verify pinned versions and security guardrails.

### Key Entities

- **Deployment Profile**: A named operational configuration defining which services run, their memory budgets, network exposure boundaries, and required secrets (Day-1 Minimal Production vs. Phase-2 Deferred Cloud Analytics vs. Local Development).
- **Database Service Role**: A scoped, non-superuser PostgreSQL identity (`elderly-microservices`, `kubo-agents`, migration runner) with explicit least-privilege access boundaries and externally supplied credentials.
- **Encrypted Backup Artifact**: A timestamped, client-side-encrypted PostgreSQL dump stored in Cloudflare R2 with associated retention metadata and a verified restore procedure.
- **Scheduled Maintenance Job**: A short-lived, scheduled execution (nightly PostgreSQL backup, daily LanceDB compaction) that performs its task, reports exit status, and releases all memory upon completion.
- **Non-PHI CDC Allowlist**: An explicit list of schema-qualified PostgreSQL tables approved for Phase-2 CDC ingestion into RisingWave and Apache Iceberg, preventing accidental replication of PHI tables.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001 (Memory Budget Compliance)**: Running the Day-1 production profile consumes at most 512 MB of memory for PostgreSQL and 0 MB of idle resident memory for compaction or analytics daemons (down from ~3.6 GB across the full analytics stack), leaving at least 3.4 GB of the 4 GB VPS available for application services and OS overhead.
- **SC-002 (Zero Public Database/Internal Port Exposure)**: 100% of Day-1 production and Phase-2 cloud analytics service ports have zero `0.0.0.0` host bindings; all database connections require TLS and reject plaintext attempts 100% of the time.
- **SC-003 (Zero Hardcoded Production Secrets)**: Automated static scans detect 0 hardcoded fallback encryption keys, 0 hardcoded SQL passwords in production/cloud profiles, and 100% fail-fast startup rejection when any required secret is omitted.
- **SC-004 (Verified Backup & Restore)**: Nightly encrypted backups to Cloudflare R2 complete with 100% client-side encryption prior to upload, and an operator can execute the documented restore verification end-to-end in under 15 minutes with 100% schema and row-count fidelity.
- **SC-005 (PHI Isolation & Retention Accuracy)**: 0 unapproved/PHI tables are registered when Phase-2 CDC sync runs, and 100% of Iceberg snapshots newer than `RETENTION_DAYS` are preserved during snapshot expiration.
- **SC-006 (Supply Chain & CI Enforcement)**: 100% of custom containers run as non-root users, 100% of container base images and Python dependencies use pinned versions (0 `:latest` tags), and 100% of CI security and lint gates execute automatically on every pull request.

## Assumptions

- **VPS Topology & Sibling Services**: `elderly-microservices` and `kubo-agents` run as co-located containers on the same 4 GB VPS and join the shared internal Docker network to reach PostgreSQL over TLS.
- **TLS Certificate Management**: TLS server certificates and keys for PostgreSQL are provisioned on the VPS host (e.g., via internal CA or automated certificate tooling) and mounted read-only into the PostgreSQL container at a documented path; generating a self-signed test certificate helper is acceptable for local/CI verification only.
- **Backup Schedule & Retention Defaults**: Nightly PostgreSQL backups default to running once daily during off-peak UTC hours (e.g., `02:00 UTC`) targeting the `kubo-backups` Cloudflare R2 bucket with a default retention window of 14 days (configurable via environment variable), using host-level scheduling (cron or systemd timer) to invoke a short-lived one-shot backup job so no extra idle daemon consumes VPS RAM.
- **LanceDB Compaction Schedule**: Daily LanceDB compaction defaults to running once daily during off-peak UTC hours (e.g., `03:00 UTC`) as a short-lived one-shot container invocation (triggered via host cron/systemd timer) targeting `kubo-lancedb` in Cloudflare R2 with `LANCEDB_RETENTION_DAYS=7`.
- **Database Role Boundaries**: By default, `elderly-microservices` receives read-write DML privileges on its application schemas, `kubo-agents` receives scoped privileges (including Context Engine read-only/read-write separation as needed), and the migration role owns schema DDL changes; exact database/schema names will be finalized during `/speckit.plan`.
- **Local Development Preservation**: Existing localhost-only developer workflows remain functional with local development defaults, while production Day-1 and Phase-2 cloud profiles enforce strict fail-fast secret and network isolation rules.
- **Cloudflare R2 Compatibility**: Cloudflare R2 is accessed exclusively over HTTPS using its S3-compatible API with the `auto` region and operator-provided R2 credentials.
