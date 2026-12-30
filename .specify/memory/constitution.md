# kubo-datastack Constitution

## Core Principles

### I. Security & Least Privilege by Default
Every production and cloud deployment profile MUST enforce encryption in transit (TLS/HTTPS), least-privilege non-superuser database roles, private or loopback-only network bindings, non-root container execution, and fail-fast secret validation. Hardcoded fallback keys, default SQL passwords, and wildcard public port bindings are prohibited in production and cloud profiles.

### II. Cost-Optimized & Resource-Bounded Profiles
Deployment profiles MUST match their target infrastructure footprint. Day-1 production targets a single 4 GB VPS with strict container memory ceilings (≤512 MB for PostgreSQL) and zero always-on maintenance or analytics daemons; heavy streaming/lakehouse components (RisingWave, Lakekeeper, Iceberg compactors) remain isolated in deferred Phase-2 profiles.

### III. Reproducible & Pinned Supply Chain
All container base images, third-party service images, and Python dependencies MUST use explicit pinned versions (zero `:latest` tags). Automated CI checks MUST lint shell scripts, Python code, Dockerfiles, and Compose manifests and scan for leaked secrets before merge.

### IV. Verified Data Durability & PHI Isolation
Production databases MUST be protected by automated client-side encrypted off-host backups with repeatable, documented restore verification. Any analytics or CDC pipeline MUST use an explicit non-PHI table allowlist rather than blanket multi-schema auto-ingestion, and MUST honor configured retention windows during snapshot expiration.

### V. Local Developer Ergonomics & Domain-Agnostic Contracts
Hardening production and cloud profiles MUST preserve fast, self-contained local developer workflows (`make up`, `make test`, `make test-lancedb`, `make test-age`) without coupling `kubo-datastack` to consumer-specific application schemas.

## Operational & Quality Standards

- All operational scripts MUST use `set -euo pipefail` (Bash) or explicit exit codes (`0` success, `1` runtime failure, `2` configuration/validation error) in Python.
- Database initialization and role provisioning MUST be idempotent and safe to re-run against existing data volumes.
- Temporary backup or compaction artifacts MUST be cleaned up unconditionally via `trap` / `finally` handlers.

## Governance

- This constitution supersedes ad-hoc deployment practices across `kubo-datastack`.
- All pull requests MUST pass CI security, lint, and unit/integration verification gates before merge.
- Amendments require updating this file and synchronizing any impacted baseline specs.

**Version**: 1.0.0 | **Ratified**: 2026-12-21 | **Last Amended**: 2026-12-21

<!-- KUBO_SPEC_SYNC_RULE_START -->
## Open Feature Spec Synchronization (NON-NEGOTIABLE)

Before merging or archiving (for example, distilling via `/speckit.blueprint-index.distill`) any branch with an open feature spec under `specs/<feature>/`, every surgical or out-of-band code change made during implementation, debugging, or review **MUST** be reflected back into the open feature's `spec.md` (and `plan.md`, `data-model.md`, `contracts/`, or `tasks.md` when affected).

- **No silent drift:** Never merge or archive a feature when the implemented behavior, interfaces, edge cases, constraints, or data models diverge from its open `spec.md`.
- **Update in the same branch:** Whenever a surgical code change alters behavior, constraints, edge cases, or contracts, update the currently open feature spec before merging and archiving.
- **Pre-merge verification:** Confirm the open feature spec accurately reflects the final code diff before merging and archiving.

## Canonical Spec-Code Synchronization (Mandatory)

1. **Canonical Sources of Truth:** `.specify/memory/blueprint.md` is the canonical architectural map ("How") and `specs/000-product-baseline/spec.md` is the canonical behavioral baseline ("What"). Consult both before designing new features or modifying existing domains.
2. **Standard Feature Entry:** Start new features with `/speckit.specify` in `specs/<###-feature>/` so existing Spec Kit workflows remain intact.
3. **Surgical Edit Lockstep:** Whenever a prompt requests a behavioral, contract, data-model, or architectural change outside `/speckit.implement`, locate the active branch's `specs/<###-feature>/` folder (or `specs/000-product-baseline/` if patching a baseline domain directly) and update `spec.md`, `plan.md`, and `contracts/` in the **same turn** as the code change. Preserve existing `FR-###` IDs.
4. **Pre-Merge Canonical Rollup:** Before merging any feature branch, run `/speckit.blueprint-index.distill` on the active feature folder, fold added/modified behavioral requirements into `specs/000-product-baseline/spec.md`, commit all changes, and confirm `git diff --quiet && git diff --cached --quiet && bash .specify/extensions/blueprint-index/scripts/bash/blueprint-state.sh check --strict` exits 0 with zero drift.
<!-- KUBO_SPEC_SYNC_RULE_END -->

## Canonical Spec-Code Synchronization (Mandatory)

1. **Canonical Sources of Truth:** `.specify/memory/blueprint.md` is the canonical architectural map ("How") and `specs/000-product-baseline/spec.md` is the canonical behavioral baseline ("What"). Consult both before designing new features or modifying existing domains.
2. **Standard Feature Entry:** Start new features with `/speckit.specify` in `specs/<###-feature>/` so existing Spec Kit workflows remain intact.
3. **Surgical Edit Lockstep:** Whenever a prompt requests a behavioral, contract, data-model, or architectural change outside `/speckit.implement`, locate the active branch's `specs/<###-feature>/` folder (or `specs/000-product-baseline/` if patching a baseline domain directly) and update `spec.md`, `plan.md`, and `contracts/` in the **same turn** as the code change. Preserve existing `FR-###` IDs.
4. **Pre-Merge Canonical Rollup:** Before merging any feature branch, run `/speckit.blueprint-index.distill` on the active feature folder, fold added/modified behavioral requirements into `specs/000-product-baseline/spec.md`, and confirm `.specify/extensions/blueprint-index/scripts/bash/blueprint-state.sh check` exits 0 with zero drift.
