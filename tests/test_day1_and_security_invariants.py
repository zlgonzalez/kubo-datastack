"""Spec-driven contract & security invariant tests for 017-day1-prod-profile (US1-US5, FR-001..FR-020)."""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]


class TestDay1ProductionProfile(unittest.TestCase):
    """US1 (FR-001..FR-006): Minimal hardened Day-1 PostgreSQL 16 profile for 4 GB VPS."""

    def test_day1_compose_and_env_exist(self) -> None:
        self.assertTrue((REPO_ROOT / "docker-compose.prod.yml").is_file())
        self.assertTrue((REPO_ROOT / ".env.prod.example").is_file())

    def test_day1_postgres_config_enforces_vps_tuning_tls_and_no_logical_wal(self) -> None:
        pg_conf = (REPO_ROOT / "config/postgres/postgresql.prod.conf").read_text(encoding="utf-8")
        self.assertRegex(pg_conf, r"(?m)^\s*wal_level\s*=\s*replica\b")
        self.assertRegex(pg_conf, r"(?m)^\s*max_replication_slots\s*=\s*0\b")
        self.assertRegex(pg_conf, r"(?m)^\s*shared_buffers\s*=\s*128MB\b")
        self.assertRegex(pg_conf, r"(?m)^\s*max_connections\s*=\s*50\b")
        self.assertRegex(pg_conf, r"(?m)^\s*ssl\s*=\s*on\b")
        self.assertRegex(pg_conf, r"(?m)^\s*password_encryption\s*=\s*scram-sha-256\b")

    def test_day1_pg_hba_enforces_hostssl_and_rejects_hostnossl(self) -> None:
        hba = (REPO_ROOT / "config/postgres/pg_hba.prod.conf").read_text(encoding="utf-8")
        self.assertRegex(hba, r"(?m)^hostssl\s+all\s+all\s+.*scram-sha-256")
        self.assertRegex(hba, r"(?m)^hostnossl\s+all\s+all\s+.*reject")

    def test_day1_compose_omits_analytics_and_has_no_host_ports(self) -> None:
        raw = (REPO_ROOT / "docker-compose.prod.yml").read_text(encoding="utf-8")
        prod_yml = "\n".join(line for line in raw.splitlines() if not line.lstrip().startswith("#"))
        self.assertNotIn("risingwave", prod_yml.lower())
        self.assertNotIn("lakekeeper", prod_yml.lower())
        self.assertNotIn("minio", prod_yml.lower())
        self.assertNotRegex(prod_yml, r"(?m)^\s*ports:\s*$")
        self.assertRegex(prod_yml, r"memory:\s*(512|384)M\b")
        self.assertIn("kubo_internal", prod_yml)

    def test_least_privilege_roles_bootstrap_exists_without_hardcoded_passwords(self) -> None:
        roles_sh = (REPO_ROOT / "docker/postgres/init-prod-roles.sh").read_text(encoding="utf-8")
        for role in ("migrator", "api_app", "agents_app"):
            self.assertIn(role, roles_sh)
        self.assertIn("REVOKE ALL ON SCHEMA public FROM PUBLIC;", roles_sh)
        self.assertNotIn("ON DATABASE oltp", roles_sh)
        ce_sql = (REPO_ROOT / "docker/postgres/init-context-engine.sql").read_text(encoding="utf-8")
        self.assertNotIn("PASSWORD 'context_engine_rw'", ce_sql)
        self.assertNotIn("PASSWORD 'context_engine_ro'", ce_sql)
        self.assertIn("REVOKE ALL ON DATABASE context_engine FROM PUBLIC;", ce_sql)
        self.assertIn("REVOKE ALL ON SCHEMA public FROM PUBLIC;", ce_sql)
        self.assertTrue((REPO_ROOT / "docker/postgres/init-context-engine.sh").is_file())


class TestBackupsAndLanceDbJobs(unittest.TestCase):
    """US2 & US3 (FR-007..FR-010, FR-019): R2 encrypted backups, restore verification, daily LanceDB job."""

    def test_backup_and_restore_scripts_and_workflows_exist(self) -> None:
        for rel in (
            "docker/backup/Dockerfile",
            "scripts/backup_postgres.sh",
            "scripts/verify_restore.sh",
            "scripts/run_lancedb_compaction_job.sh",
            ".github/workflows/verify-restore.yml",
            ".github/workflows/lancedb-compaction.yml",
        ):
            self.assertTrue((REPO_ROOT / rel).is_file(), f"Missing {rel}")

    def test_env_prod_example_configures_r2_buckets_and_https(self) -> None:
        env_prod = (REPO_ROOT / ".env.prod.example").read_text(encoding="utf-8")
        self.assertIn("BACKUP_R2_BUCKET=kubo-backups", env_prod)
        self.assertIn("BACKUP_RETENTION_DAYS=14", env_prod)
        self.assertIn("LANCEDB_BUCKET=kubo-lancedb", env_prod)
        self.assertIn("LANCEDB_ALLOW_HTTP=false", env_prod)


class TestPhase2HardeningAndContainerSecurity(unittest.TestCase):
    """US4 & US5 (FR-011..FR-020): Phase-2 safety guards, non-root containers, pinned deps, CI."""

    def test_cloud_compose_removes_fallback_secrets_binds_loopback_and_pins_images(self) -> None:
        raw = (REPO_ROOT / "docker-compose.cloud.yml").read_text(encoding="utf-8")
        cloud_yml = "\n".join(line for line in raw.splitlines() if not line.lstrip().startswith("#"))
        self.assertNotIn("ThisIsA32ByteLongEncryptionKey123!", cloud_yml)
        self.assertIn("${LAKEKEEPER_ENCRYPTION_KEY:?", cloud_yml)
        self.assertNotIn(":latest", cloud_yml)
        # All published host ports under `ports:` blocks must be bound to 127.0.0.1
        port_lines = []
        in_ports = False
        for line in cloud_yml.splitlines():
            if re.match(r"^\s*ports:\s*$", line):
                in_ports = True
                continue
            if in_ports:
                m = re.match(r'^\s*-\s*["\']?([^"\'\n]+)["\']?\s*$', line)
                if m:
                    port_lines.append(m.group(1).strip())
                elif line.strip():
                    in_ports = False
        self.assertGreaterEqual(len(port_lines), 4)
        for p in port_lines:
            self.assertTrue(p.startswith("127.0.0.1:"), f"Port binding not loopback-only: {p}")

    def test_telemetry_sql_has_no_hardcoded_credentials(self) -> None:
        sql = (REPO_ROOT / "sql/01_telemetry_streaming_pipeline.sql").read_text(encoding="utf-8")
        self.assertNotIn("password = 'postgres'", sql)
        self.assertNotIn("s3.access.key = 'minioadmin'", sql)
        self.assertNotIn("s3.secret.key = 'minioadmin'", sql)
        self.assertTrue((REPO_ROOT / "scripts/apply_telemetry_pipeline.sh").is_file())

    def test_all_custom_dockerfiles_non_root_and_pinned(self) -> None:
        for rel in (
            "docker/compactor/Dockerfile",
            "docker/minio-init/Dockerfile",
            "docker/backup/Dockerfile",
        ):
            content = (REPO_ROOT / rel).read_text(encoding="utf-8")
            self.assertNotIn(":latest", content, f"Floating :latest tag in {rel}")
            self.assertRegex(content, r"(?m)^USER\s+(?!root\b|0\b)\S+", f"Missing non-root USER in {rel}")

        reqs = (REPO_ROOT / "docker/compactor/requirements.txt").read_text(encoding="utf-8")
        pkg_lines = [line.strip() for line in reqs.splitlines() if line.strip() and not line.strip().startswith("#")]
        self.assertGreaterEqual(len(pkg_lines), 5)
        for line in pkg_lines:
            self.assertIn("==", line, f"Unpinned Python requirement: {line}")

    def test_local_compose_has_no_latest_tags(self) -> None:
        local_yml = (REPO_ROOT / "docker-compose.yml").read_text(encoding="utf-8")
        self.assertNotIn(":latest", local_yml)

    def test_security_lint_workflow_and_invariant_script_exist(self) -> None:
        self.assertTrue((REPO_ROOT / "scripts/check_security_invariants.sh").is_file())
        self.assertTrue((REPO_ROOT / ".github/workflows/security-lint.yml").is_file())

    def test_prod_workflows_do_not_interpolate_inputs_in_run_blocks(self) -> None:
        for rel in (
            ".github/workflows/lancedb-compaction.yml",
            ".github/workflows/verify-restore.yml",
        ):
            content = (REPO_ROOT / rel).read_text(encoding="utf-8")
            in_run = False
            for line in content.splitlines():
                if re.match(r"^\s*run:\s*", line):
                    in_run = True
                    self.assertNotIn("${{ inputs.", line, f"Direct inputs interpolation in {rel}")
                    continue
                if in_run:
                    if re.match(r"^\s{0,6}\S", line):
                        in_run = False
                    else:
                        self.assertNotIn("${{ inputs.", line, f"Direct inputs interpolation in {rel}: {line}")


if __name__ == "__main__":
    unittest.main()
