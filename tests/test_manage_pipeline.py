"""Unit tests for Phase-2 CDC pipeline identifier validation and non-PHI allowlist (US4, FR-014)."""

from __future__ import annotations

import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS_DIR = REPO_ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import manage_pipeline  # noqa: E402


class TestIdentifierValidation(unittest.TestCase):
    """FR-014: Strict PostgreSQL identifier validation prevents SQL injection."""

    def test_valid_identifiers_accepted(self) -> None:
        for ident in ("public", "orders", "telemetry_event_staging", "_audit_1", "A" * 63):
            self.assertEqual(manage_pipeline.validate_identifier(ident, "table"), ident)

    def test_invalid_identifiers_rejected(self) -> None:
        invalid_cases = [
            "",
            "1leading_digit",
            "orders; DROP TABLE users;--",
            "public.orders",
            "bad-hyphen",
            "space name",
            "quote'name",
            'double"quote',
            "a" * 64,
        ]
        for ident in invalid_cases:
            with self.subTest(ident=ident):
                with self.assertRaises(ValueError):
                    manage_pipeline.validate_identifier(ident, "table")


class TestNonPhiAllowlist(unittest.TestCase):
    """US4 / FR-014: Explicit non-PHI table allowlist replaces --schema all default."""

    def test_parse_allowlist_from_csv(self) -> None:
        entries = manage_pipeline.parse_allowlist(
            allowlist_csv="telemetry.telemetry_event_staging, public.orders",
            allowlist_file=None,
        )
        self.assertEqual(
            entries,
            [("telemetry", "telemetry_event_staging"), ("public", "orders")],
        )

    def test_parse_allowlist_from_file_ignores_comments(self) -> None:
        with tempfile.NamedTemporaryFile("w", delete=False, encoding="utf-8") as tmp:
            tmp.write("# Non-PHI allowlist\n\ntelemetry.events\npublic.products # inline comment\n")
            tmp_path = tmp.name
        try:
            entries = manage_pipeline.parse_allowlist(allowlist_csv=None, allowlist_file=tmp_path)
            self.assertEqual(entries, [("telemetry", "events"), ("public", "products")])
        finally:
            os.unlink(tmp_path)

    def test_parse_allowlist_rejects_unqualified_or_invalid_entry(self) -> None:
        with self.assertRaises(ValueError):
            manage_pipeline.parse_allowlist(allowlist_csv="orders_without_schema", allowlist_file=None)
        with self.assertRaises(ValueError):
            manage_pipeline.parse_allowlist(allowlist_csv="public.orders;DROP", allowlist_file=None)

    def test_sync_all_requires_allowlist_by_default(self) -> None:
        with mock.patch.dict(os.environ, {"CDC_TABLE_ALLOWLIST": "", "CDC_ALLOWLIST_FILE": ""}, clear=False):
            with self.assertRaises(SystemExit) as ctx:
                manage_pipeline.sync_all(schema="all", allow_all_schemas=False)
            self.assertEqual(ctx.exception.code, 2)

    def test_sync_all_blocks_allow_all_schemas_unless_explicitly_local(self) -> None:
        for env_name in ("prod", "cloud", "", "staging"):
            with self.subTest(kubo_env=env_name):
                with mock.patch.dict(os.environ, {"KUBO_ENV": env_name}, clear=False):
                    with self.assertRaises(SystemExit) as ctx:
                        manage_pipeline.sync_all(schema="all", allow_all_schemas=True)
                    self.assertEqual(ctx.exception.code, 2)

    def test_sync_all_registers_only_allowlisted_tables(self) -> None:
        with mock.patch.object(manage_pipeline, "register_table") as mock_register:
            manage_pipeline.sync_all(
                allowlist_csv="telemetry.telemetry_event_staging,public.orders",
                allow_all_schemas=False,
            )
            self.assertEqual(mock_register.call_count, 2)
            mock_register.assert_any_call(
                "telemetry_event_staging",
                "telemetry",
                background_ddl=None,
                parallelism=None,
            )
            mock_register.assert_any_call(
                "orders",
                "public",
                background_ddl=None,
                parallelism=None,
            )


if __name__ == "__main__":
    unittest.main()
