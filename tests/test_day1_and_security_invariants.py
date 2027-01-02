"""Spec-driven contract & security invariant tests for 017-day1-prod-profile (US1-US5, FR-001..FR-020)."""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]


class TestDay1ProductionProfile(unittest.TestCase):
    """US1 (FR-001..FR-006): Minimal hardened Day-1 PostgreSQL 16 profile for 2 GB VPS."""

    def test_day1_compose_and_env_exist(self) -> None:
        self.assertTrue((REPO_ROOT / "docker-compose.prod.yml").is_file())
        self.assertTrue((REPO_ROOT / ".env.prod.example").is_file())

    def test_day1_postgres_config_enforces_vps_tuning_tls_and_no_logical_wal(self) -> None:
        pg_conf = (REPO_ROOT / "config/postgres/postgresql.prod.conf").read_text(encoding="utf-8")
        self.assertRegex(pg_conf, r"(?m)^\s*wal_level\s*=\s*replica\b")
        self.assertRegex(pg_conf, r"(?m)^\s*max_replication_slots\s*=\s*0\b")
        self.assertRegex(pg_conf, r"(?m)^\s*shared_buffers\s*=\s*96MB\b")
        self.assertRegex(pg_conf, r"(?m)^\s*max_connections\s*=\s*35\b")
        self.assertRegex(pg_conf, r"(?m)^\s*temp_buffers\s*=\s*4MB\b")
        self.assertRegex(pg_conf, r"(?m)^\s*statement_timeout\s*=\s*'30s'")
        self.assertRegex(pg_conf, r"(?m)^\s*lock_timeout\s*=\s*'5s'")
        self.assertRegex(pg_conf, r"(?m)^\s*idle_in_transaction_session_timeout\s*=\s*'60s'")
        self.assertRegex(pg_conf, r"(?m)^\s*ssl\s*=\s*on\b")
        self.assertRegex(pg_conf, r"(?m)^\s*ssl_min_protocol_version\s*=\s*'TLSv1\.2'")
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
        # 2 GB VPS memory limits: postgres=384M, backup=192M, lancedb-compactor=384M
        self.assertEqual(len(re.findall(r"memory:\s*384M\b", prod_yml)), 2)
        self.assertEqual(len(re.findall(r"memory:\s*192M\b", prod_yml)), 1)
        self.assertNotRegex(prod_yml, r"memory:\s*(512|256)M\b")
        # Container hardening across all 3 prod services
        self.assertEqual(prod_yml.count("no-new-privileges:true"), 3)
        self.assertEqual(len(re.findall(r"(?m)^\s*cap_drop:\s*$", prod_yml)), 3)
        self.assertIn("ENABLE_CONTEXT_ENGINE: ${ENABLE_CONTEXT_ENGINE:-false}", prod_yml)
        self.assertIn("kubo_internal", prod_yml)

    def test_least_privilege_roles_bootstrap_exists_without_hardcoded_passwords(self) -> None:
        roles_sh = (REPO_ROOT / "docker/postgres/init-prod-roles.sh").read_text(encoding="utf-8")
        for role in ("migrator", "api_app", "agents_app"):
            self.assertIn(role, roles_sh)
        self.assertIn("REVOKE ALL ON SCHEMA public FROM PUBLIC;", roles_sh)
        self.assertIn("GRANT CONNECT, CREATE ON DATABASE %I TO migrator", roles_sh)
        self.assertIn("GRANT CONNECT ON DATABASE %I TO api_app", roles_sh)
        self.assertIn("GRANT CONNECT ON DATABASE %I TO agents_app", roles_sh)
        self.assertIn("idx_agents_sessions_tenant_patient", roles_sh)
        self.assertIn("idx_agents_sessions_tenant_updated", roles_sh)
        self.assertNotIn("ON DATABASE oltp", roles_sh)
        ce_sql = (REPO_ROOT / "docker/postgres/init-context-engine.sql").read_text(encoding="utf-8")
        self.assertNotIn("PASSWORD 'context_engine_rw'", ce_sql)
        self.assertNotIn("PASSWORD 'context_engine_ro'", ce_sql)
        self.assertIn("REVOKE ALL ON DATABASE context_engine FROM PUBLIC;", ce_sql)
        self.assertIn("REVOKE ALL ON SCHEMA public FROM PUBLIC;", ce_sql)
        ce_sh = (REPO_ROOT / "docker/postgres/init-context-engine.sh").read_text(encoding="utf-8")
        self.assertIn('ENABLE_CONTEXT_ENGINE="${ENABLE_CONTEXT_ENGINE:-true}"', ce_sh)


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

    def test_lancedb_compaction_job_fails_fast_with_exit_2_on_missing_or_invalid_config(self) -> None:
        script = str(REPO_ROOT / "scripts/run_lancedb_compaction_job.sh")
        base_env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "S3_ENDPOINT": "https://example.r2.cloudflarestorage.com",
            "AWS_ACCESS_KEY_ID": "test-key",
            "AWS_SECRET_ACCESS_KEY": "test-secret",
            "LANCEDB_BUCKET": "kubo-lancedb",
            "LANCEDB_ALLOW_HTTP": "false",
            "BACKUP_R2_BUCKET": "kubo-backups",
        }

        for missing_var in ("S3_ENDPOINT", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"):
            for bad_val in (None, "", "   "):
                env = {k: v for k, v in base_env.items() if k != missing_var}
                if bad_val is not None:
                    env[missing_var] = bad_val
                res = subprocess.run(["bash", script], env=env, capture_output=True, text=True, check=False)
                self.assertEqual(res.returncode, 2, f"Expected exit 2 when {missing_var}={bad_val!r}")
                self.assertIn(f"CONFIG ERROR: {missing_var} is required", res.stderr)

        http_env = {**base_env, "S3_ENDPOINT": "http://user:pass@example.r2.cloudflarestorage.com"}
        res = subprocess.run(["bash", script], env=http_env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 2)
        self.assertIn("must use https://", res.stderr)
        self.assertNotIn("user:pass", res.stderr)

        allow_http_env = {**base_env, "LANCEDB_ALLOW_HTTP": "true"}
        res = subprocess.run(["bash", script], env=allow_http_env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 2)
        self.assertIn("LANCEDB_ALLOW_HTTP=false", res.stderr)

        bad_uri_env = {**base_env, "LANCEDB_URI": "https://example.r2.cloudflarestorage.com/kubo-lancedb"}
        res = subprocess.run(["bash", script], env=bad_uri_env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 2)
        self.assertIn("must use s3:// scheme", res.stderr)

        uri_collision_env = {**base_env, "LANCEDB_URI": "s3://kubo-backups/prefix"}
        res = subprocess.run(["bash", script], env=uri_collision_env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 2)
        self.assertIn("isolated from BACKUP_R2_BUCKET", res.stderr)

        collision_env = {**base_env, "LANCEDB_BUCKET": "kubo-backups"}
        res = subprocess.run(["bash", script], env=collision_env, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 2)
        self.assertIn("isolated from BACKUP_R2_BUCKET", res.stderr)

    def _assert_workflow_guard_contract(
        self,
        rel_path: str,
        required_secrets: tuple[str, ...],
        expected_notice_substr: str,
        partial_missing_secret: str,
    ) -> None:
        wf = (REPO_ROOT / rel_path).read_text(encoding="utf-8")

        # Concurrency group prevents overlapping scheduled/manual runs
        self.assertRegex(wf, r"(?m)^concurrency:\s*$")
        self.assertRegex(wf, r"(?m)^\s+cancel-in-progress:\s*false\s*$")

        # Dynamically verify EVERY step after `check_config` is gated on `configured == 'true'`
        steps_match = re.search(r"(?m)^    steps:\n(.*)", wf, flags=re.DOTALL)
        self.assertIsNotNone(steps_match, f"Could not locate steps block in {rel_path}")
        step_blocks = re.split(r"(?m)^      - name: ", steps_match.group(1))[1:]
        self.assertGreaterEqual(len(step_blocks), 2, f"Expected >=2 steps in {rel_path}")
        self.assertIn("id: check_config", step_blocks[0])

        gate_expr = "if: steps.check_config.outputs.configured == 'true'"
        for idx, block in enumerate(step_blocks[1:], start=2):
            self.assertIn(gate_expr, block, f"Step #{idx} in {rel_path} is not gated on check_config")

        # Verify `check_config` binds only boolean presence flags (never raw secrets) in `env:`
        check_step = step_blocks[0]
        self.assertIn("EVENT_NAME: ${{ github.event_name }}", check_step)
        self.assertIn("ALLOW_UNCONFIGURED_SCHEDULE_SKIP: ${{ vars.ALLOW_UNCONFIGURED_SCHEDULE_SKIP }}", check_step)
        for secret in required_secrets:
            self.assertIn(f"HAS_{secret}: ${{{{ secrets.{secret} != '' }}}}", check_step)
            self.assertNotIn(f"${{{{ secrets.{secret} }}}}", check_step)

        match = re.search(r"run:\s*\|\n((?:[ ]{10}.*\n|\n)+)", check_step, flags=re.DOTALL)
        self.assertIsNotNone(match, f"Could not locate check_config run block in {rel_path}")
        step_script = textwrap.dedent(match.group(1))

        def run_guard(extra_env: dict[str, str]) -> tuple[subprocess.CompletedProcess[str], str]:
            with tempfile.NamedTemporaryFile(mode="w+", encoding="utf-8") as gh_out:
                env = {
                    "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
                    "GITHUB_OUTPUT": gh_out.name,
                    **extra_env,
                }
                proc = subprocess.run(
                    ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step_script],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=False,
                )
                gh_out.seek(0)
                return proc, gh_out.read().strip()

        all_false = {f"HAS_{s}": "false" for s in required_secrets}
        all_true = {f"HAS_{s}": "true" for s in required_secrets}

        # 1. Scheduled run with all secrets unset + opt-in skip enabled -> skips cleanly (exit 0)
        proc, out = run_guard({"EVENT_NAME": "schedule", "ALLOW_UNCONFIGURED_SCHEDULE_SKIP": "true", **all_false})
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(out, "configured=false")
        self.assertIn(expected_notice_substr, proc.stdout)

        # 2. Scheduled run with all secrets unset + opt-in skip unset/false -> fails closed (exit 2)
        for skip_val in ("", "false"):
            proc, out = run_guard(
                {"EVENT_NAME": "schedule", "ALLOW_UNCONFIGURED_SCHEDULE_SKIP": skip_val, **all_false}
            )
            self.assertEqual(proc.returncode, 2, f"Expected fail-closed exit 2 when skip={skip_val!r}")
            self.assertEqual(out, "configured=false")
            self.assertIn("::error::Missing required", proc.stdout)

        # 3. Manual workflow_dispatch with all secrets unset (even with opt-in skip=true) -> fails fast (exit 2)
        proc, out = run_guard(
            {"EVENT_NAME": "workflow_dispatch", "ALLOW_UNCONFIGURED_SCHEDULE_SKIP": "true", **all_false}
        )
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(out, "configured=false")
        self.assertIn("::error::Missing required", proc.stdout)

        # 4. Partial secrets (all but one present) on schedule even with skip=true -> fails fast (exit 2)
        partial = {**all_true, f"HAS_{partial_missing_secret}": "false"}
        proc, out = run_guard({"EVENT_NAME": "schedule", "ALLOW_UNCONFIGURED_SCHEDULE_SKIP": "true", **partial})
        self.assertEqual(proc.returncode, 2)
        self.assertEqual(out, "configured=false")
        self.assertIn(partial_missing_secret, proc.stdout)

        # 5. All secrets present -> proceeds (exit 0, configured=true)
        proc, out = run_guard({"EVENT_NAME": "schedule", **all_true})
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(out, "configured=true")

    def test_lancedb_compaction_workflow_config_guard_behavior(self) -> None:
        self._assert_workflow_guard_contract(
            ".github/workflows/lancedb-compaction.yml",
            ("R2_S3_ENDPOINT", "LANCEDB_R2_ACCESS_KEY_ID", "LANCEDB_R2_SECRET_ACCESS_KEY"),
            "::notice::Skipping scheduled LanceDB compaction",
            "LANCEDB_R2_SECRET_ACCESS_KEY",
        )

    def test_verify_restore_workflow_config_guard_behavior(self) -> None:
        self._assert_workflow_guard_contract(
            ".github/workflows/verify-restore.yml",
            ("BACKUP_R2_ENDPOINT", "BACKUP_R2_ACCESS_KEY_ID", "BACKUP_R2_SECRET_ACCESS_KEY", "BACKUP_AGE_IDENTITY"),
            "::notice::Skipping scheduled backup restore verification",
            "BACKUP_AGE_IDENTITY",
        )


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
                    self.assertNotIn("${{", line, f"Direct GHA expression interpolation in {rel}")
                    continue
                if in_run:
                    if re.match(r"^\s{0,6}\S", line):
                        in_run = False
                    else:
                        self.assertNotIn("${{", line, f"Direct GHA expression interpolation in {rel}: {line}")


if __name__ == "__main__":
    unittest.main()
