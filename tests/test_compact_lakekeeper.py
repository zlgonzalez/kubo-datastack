"""Unit tests for Iceberg snapshot expiration RETENTION_DAYS enforcement (US4, FR-015)."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
import os
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS_DIR = REPO_ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))


def _install_optional_stubs() -> None:
    """Allow importing compact_lakekeeper in minimal environments without heavy wheels."""
    for mod_name in (
        "duckdb",
        "pyarrow",
        "pyiceberg",
        "pyiceberg.catalog",
        "pyiceberg.catalog.rest",
        "pyiceberg.io",
        "pyiceberg.io.pyarrow",
        "pyiceberg.manifest",
    ):
        if mod_name not in sys.modules:
            sys.modules[mod_name] = types.ModuleType(mod_name)
    sys.modules["duckdb"].DuckDBPyConnection = object
    sys.modules["pyarrow"].Table = object
    sys.modules["pyiceberg.catalog.rest"].RestCatalog = object
    sys.modules["pyiceberg.io"].load_file_io = lambda *a, **k: None
    sys.modules["pyiceberg.io.pyarrow"].schema_to_pyarrow = lambda *a, **k: None

    class _ManifestContent:
        DELETES = "DELETES"

    sys.modules["pyiceberg.manifest"].ManifestContent = _ManifestContent


_install_optional_stubs()
import compact_lakekeeper  # noqa: E402


class TestRetentionDaysParsing(unittest.TestCase):
    """FR-015: RETENTION_DAYS parsing and validation."""

    def test_default_retention_days_is_seven(self) -> None:
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("RETENTION_DAYS", None)
            self.assertEqual(compact_lakekeeper.parse_retention_days(None), 7)

    def test_valid_cli_and_env_retention_days(self) -> None:
        with mock.patch.dict(os.environ, {"RETENTION_DAYS": "14"}, clear=False):
            self.assertEqual(compact_lakekeeper.parse_retention_days(None), 14)
            self.assertEqual(compact_lakekeeper.parse_retention_days(3), 3)
            self.assertEqual(compact_lakekeeper.parse_retention_days(0), 0)

    def test_invalid_retention_days_exits_with_code_2(self) -> None:
        for bad_val in ("-1", "abc", "3.5"):
            with self.subTest(bad_val=bad_val):
                with mock.patch.dict(os.environ, {"RETENTION_DAYS": bad_val}, clear=False):
                    with self.assertRaises(SystemExit) as ctx:
                        compact_lakekeeper.parse_retention_days(None)
                    self.assertEqual(ctx.exception.code, 2)


class TestSnapshotExpirationCutoff(unittest.TestCase):
    """FR-015: Expire only non-current snapshots older than now(UTC) - RETENTION_DAYS."""

    def test_has_expired_snapshots_respects_cutoff(self) -> None:
        now = datetime(2026, 12, 21, 12, 0, 0, tzinfo=timezone.utc)
        cutoff = compact_lakekeeper.compute_retention_cutoff(retention_days=7, now=now)
        self.assertEqual(cutoff, now - timedelta(days=7))

        recent_snap = types.SimpleNamespace(
            snapshot_id=2,
            timestamp_ms=int((now - timedelta(days=2)).timestamp() * 1000),
        )
        current_snap = types.SimpleNamespace(
            snapshot_id=3,
            timestamp_ms=int(now.timestamp() * 1000),
        )
        old_snap = types.SimpleNamespace(
            snapshot_id=1,
            timestamp_ms=int((now - timedelta(days=10)).timestamp() * 1000),
        )

        # Only recent + current snapshots -> nothing should expire
        self.assertFalse(
            compact_lakekeeper.has_expired_snapshots([recent_snap, current_snap], current_snap.snapshot_id, cutoff)
        )
        # Old snapshot present -> should expire
        self.assertTrue(
            compact_lakekeeper.has_expired_snapshots(
                [old_snap, recent_snap, current_snap], current_snap.snapshot_id, cutoff
            )
        )
        # Even if current snapshot itself is older than cutoff, never expire current snapshot alone
        self.assertFalse(
            compact_lakekeeper.has_expired_snapshots([old_snap], old_snap.snapshot_id, cutoff)
        )


if __name__ == "__main__":
    unittest.main()
