#!/usr/bin/env python3
"""
kubo-datastack/scripts/compact_lancedb.py
Generic LanceDB table compaction and retention-based old-version pruning runner.
Mirrors scripts/compact_lakekeeper.py for Apache Iceberg tables.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from datetime import timedelta
from pathlib import Path
from typing import Any, Dict, List, Optional

import lancedb

ROOT_DIR = Path(__file__).resolve().parent.parent


def load_env_file() -> Dict[str, str]:
    """Read key=value defaults from ROOT_DIR/.env without mutating os.environ."""
    defaults: Dict[str, str] = {}
    env_path = ROOT_DIR / ".env"
    if not env_path.is_file():
        return defaults
    for raw_line in env_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        if line.startswith("export "):
            line = line[len("export "):].strip()
        key, value = line.split("=", 1)
        val = value.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in {"'", '"'}:
            val = val[1:-1]
        defaults[key.strip()] = val
    return defaults


def get_env(key: str, defaults: Dict[str, str], fallback: Optional[str] = None) -> Optional[str]:
    value = os.environ.get(key)
    if value is not None and value != "":
        return value
    env_val = defaults.get(key)
    if env_val is not None and env_val != "":
        return env_val
    return fallback


def _parse_bucket_from_s3_uri(uri: str, fallback: str) -> str:
    if not uri.startswith("s3://"):
        return fallback
    parsed = uri[5:].split("/", 1)[0].strip()
    return parsed or fallback


def resolve_lancedb_connection_params() -> Dict[str, Any]:
    """Resolve LanceDB URI and storage_options from env without mutating os.environ."""
    defaults = load_env_file()
    in_docker = Path("/.dockerenv").exists()

    s3_bucket = get_env("S3_BUCKET", defaults, "warehouse") or "warehouse"
    backup_bucket = get_env("BACKUP_R2_BUCKET", defaults)
    bucket = get_env("LANCEDB_BUCKET", defaults, "lancedb") or "lancedb"
    uri = get_env("LANCEDB_URI", defaults) or f"s3://{bucket}"
    bucket = _parse_bucket_from_s3_uri(uri, bucket)

    if uri.startswith("s3://") and bucket == s3_bucket:
        raise ValueError(
            f"Managed LanceDB bucket '{bucket}' must be isolated from Iceberg S3_BUCKET '{s3_bucket}'."
        )
    if uri.startswith("s3://") and backup_bucket and bucket == backup_bucket:
        raise ValueError(
            f"Managed LanceDB bucket '{bucket}' must be isolated from BACKUP_R2_BUCKET '{backup_bucket}'."
        )

    endpoint = get_env("S3_ENDPOINT", defaults) or get_env("AWS_ENDPOINT_URL", defaults)
    if endpoint and not in_docker and "://minio:" in endpoint:
        endpoint = endpoint.replace("://minio:", "://localhost:")

    region = get_env("S3_REGION", defaults) or get_env("AWS_DEFAULT_REGION", defaults) or "us-east-1"
    access_key = get_env("AWS_ACCESS_KEY_ID", defaults)
    secret_key = get_env("AWS_SECRET_ACCESS_KEY", defaults)
    session_token = get_env("AWS_SESSION_TOKEN", defaults)

    path_style_default = "true" if endpoint else "false"
    path_style = (get_env("S3_PATH_STYLE_ACCESS", defaults, path_style_default) or path_style_default).lower() == "true"
    allow_http_default = "true" if (endpoint and endpoint.startswith("http://")) else "false"
    allow_http = (get_env("LANCEDB_ALLOW_HTTP", defaults, allow_http_default) or allow_http_default).lower() == "true"

    storage_options: Optional[Dict[str, str]] = None
    if uri.startswith("s3://"):
        raw_options: Dict[str, Optional[str]] = {
            "aws_endpoint": endpoint,
            "aws_access_key_id": access_key,
            "aws_secret_access_key": secret_key,
            "aws_session_token": session_token,
            "aws_region": region,
            "allow_http": "true" if allow_http else "false",
            "aws_virtual_hosted_style_request": "false" if path_style else "true",
        }
        storage_options = {k: v for k, v in raw_options.items() if v is not None}

    retention_raw = get_env("LANCEDB_RETENTION_DAYS", defaults, "7") or "7"
    try:
        retention_days = int(retention_raw)
    except ValueError as exc:
        raise ValueError(f"Invalid LANCEDB_RETENTION_DAYS value: {retention_raw!r}") from exc
    if retention_days < 0:
        raise ValueError(f"LANCEDB_RETENTION_DAYS must be >= 0 (got {retention_days}).")

    return {
        "uri": uri,
        "bucket": bucket,
        "endpoint": endpoint,
        "region": region,
        "access_key_id": access_key,
        "secret_access_key": secret_key,
        "session_token": session_token,
        "allow_http": allow_http,
        "path_style_access": path_style,
        "storage_options": storage_options,
        "retention_days": retention_days,
    }


def list_table_names(db: Any) -> List[str]:
    result = db.list_tables()
    if hasattr(result, "tables"):
        return list(result.tables)
    return list(result)


def compact_single_table(table: Any, table_name: str, older_than_days: int) -> Dict[str, Any]:
    """Compact fragments and prune versions older than older_than_days for one table."""
    if older_than_days < 0:
        raise ValueError(f"older_than_days must be >= 0 (got {older_than_days}).")

    row_count_before = int(table.count_rows())
    version_before = int(getattr(table, "version", 0))
    cleanup_delta = timedelta(days=older_than_days)

    if row_count_before == 0:
        if version_before > 1 and hasattr(table, "cleanup_old_versions"):
            table.cleanup_old_versions(older_than=cleanup_delta, delete_unverified=False)
        return {
            "table_name": table_name,
            "status": "skipped_empty",
            "row_count_before": 0,
            "row_count_after": 0,
            "version_before": version_before,
            "version_after": int(getattr(table, "version", version_before)),
            "older_than_days": older_than_days,
        }

    if hasattr(table, "optimize"):
        table.optimize(cleanup_older_than=cleanup_delta, delete_unverified=False)
    else:
        if hasattr(table, "compact_files"):
            table.compact_files()
        if hasattr(table, "cleanup_old_versions"):
            table.cleanup_old_versions(older_than=cleanup_delta, delete_unverified=False)

    row_count_after = int(table.count_rows())
    version_after = int(getattr(table, "version", version_before))

    if row_count_after < row_count_before:
        raise RuntimeError(
            f"Unexpected row loss during compaction on '{table_name}': "
            f"before={row_count_before}, after={row_count_after}"
        )

    status = "compacted_with_concurrent_writes" if row_count_after > row_count_before else "compacted"
    return {
        "table_name": table_name,
        "status": status,
        "row_count_before": row_count_before,
        "row_count_after": row_count_after,
        "version_before": version_before,
        "version_after": version_after,
        "older_than_days": older_than_days,
    }


def compact_tables(
    target_table: Optional[str] = None,
    older_than_days: Optional[int] = None,
    skip_missing: bool = False,
) -> Dict[str, Any]:
    """Compact one or all managed LanceDB tables with per-table error isolation."""
    params = resolve_lancedb_connection_params()
    retention_days = params["retention_days"] if older_than_days is None else older_than_days
    if retention_days < 0:
        raise ValueError(f"--older-than-days must be >= 0 (got {retention_days}).")

    db = lancedb.connect(params["uri"], storage_options=params["storage_options"])
    existing_tables = list_table_names(db)

    if target_table:
        if target_table not in existing_tables:
            if skip_missing:
                return {
                    "uri": params["uri"],
                    "retention_days": retention_days,
                    "has_errors": False,
                    "tables": [
                        {
                            "table_name": target_table,
                            "status": "skipped_not_in_lancedb",
                        }
                    ],
                }
            raise LookupError(f"LanceDB table '{target_table}' not found at '{params['uri']}'.")
        targets = [target_table]
    else:
        targets = sorted(existing_tables)

    reports: List[Dict[str, Any]] = []
    has_errors = False
    for name in targets:
        try:
            tbl = db.open_table(name)
            reports.append(compact_single_table(tbl, name, retention_days))
        except Exception as exc:
            has_errors = True
            reports.append({"table_name": name, "status": "error", "error": str(exc)})

    return {
        "uri": params["uri"],
        "retention_days": retention_days,
        "has_errors": has_errors,
        "tables": reports,
    }


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Compact managed LanceDB tables and prune old versions")
    parser.add_argument("--table", default=None, help="Optional single table name to compact")
    parser.add_argument(
        "--older-than-days",
        type=int,
        default=None,
        help="Prune versions older than N days (default: LANCEDB_RETENTION_DAYS or 7)",
    )
    parser.add_argument(
        "--skip-missing",
        action="store_true",
        help="Skip cleanly when --table does not exist in LanceDB (used by unified run_compaction.sh)",
    )
    parser.add_argument("--json", action="store_true", dest="json_output", help="Emit JSON output")
    args = parser.parse_args(argv)

    try:
        result = compact_tables(
            target_table=args.table,
            older_than_days=args.older_than_days,
            skip_missing=args.skip_missing,
        )
    except Exception as exc:
        print(f"Error compacting LanceDB tables: {exc}", file=sys.stderr)
        return 1

    if args.json_output:
        print(json.dumps(result, indent=2))
    else:
        if not result["tables"]:
            print(f"No LanceDB tables found at {result['uri']}.")
        for item in result["tables"]:
            status = item["status"]
            if status == "skipped_not_in_lancedb":
                print(f"[info] Table '{item['table_name']}' is not in LanceDB; skipping.")
            elif status == "error":
                print(f"✗ {item['table_name']}: {item['error']}", file=sys.stderr)
            else:
                print(
                    f"✓ {item['table_name']}: {status} "
                    f"(rows: {item['row_count_before']} -> {item['row_count_after']}, "
                    f"version: {item['version_before']} -> {item['version_after']}, "
                    f"retention: {item['older_than_days']}d)"
                )
    return 1 if result.get("has_errors") else 0


if __name__ == "__main__":
    raise SystemExit(main())
