#!/usr/bin/env python3
"""
kubo-datastack/scripts/manage_lancedb.py
Domain-agnostic operational CLI for managed LanceDB storage, declarative table
registration, inspection, vector/FTS indexing, compaction, and deletion.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import lancedb
import pyarrow as pa

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from compact_lancedb import (  # noqa: E402
    compact_tables,
    list_table_names,
    resolve_lancedb_connection_params,
)

TABLE_NAME_RE = re.compile(r"^[a-zA-Z][a-zA-Z0-9_-]{0,63}$")
FIELD_NAME_RE = re.compile(r"^[a-zA-Z_][a-zA-Z0-9_]*$")
VALID_SCALAR_TYPES: Dict[str, pa.DataType] = {
    "string": pa.string(),
    "int32": pa.int32(),
    "int64": pa.int64(),
    "float32": pa.float32(),
    "float64": pa.float64(),
    "bool": pa.bool_(),
    "timestamp": pa.timestamp("us", tz="UTC"),
}
VALID_INDEX_KINDS = {"fts", "vector"}
VALID_METRICS = {"cosine", "l2", "dot"}
ALLOWED_ROOT_KEYS = {"table_name", "description", "fields", "indexes"}
ALLOWED_FIELD_KEYS = {"name", "type", "dimension", "nullable"}
ALLOWED_INDEX_KEYS = {"kind", "column", "metric", "replace"}
MIN_VECTOR_INDEX_ROWS = 256
MAX_VECTOR_DIMENSION = 65536


class SchemaValidationError(ValueError):
    """Raised when a declarative JSON table schema violates table-schema.schema.json."""


def _reject_extra_keys(obj: Dict[str, Any], allowed: set[str], context: str) -> None:
    extra = sorted(set(obj.keys()) - allowed)
    if extra:
        raise SchemaValidationError(f"Unexpected properties in {context}: {', '.join(extra)}")


def _validate_field(field: Any) -> Tuple[str, str, pa.Field]:
    if not isinstance(field, dict):
        raise SchemaValidationError("Each field entry must be a JSON object.")
    _reject_extra_keys(field, ALLOWED_FIELD_KEYS, "field")
    name = field.get("name")
    ftype = field.get("type")
    if not isinstance(name, str) or not FIELD_NAME_RE.match(name):
        raise SchemaValidationError(f"Invalid field name: {name!r}")
    if ftype == "vector":
        dim = field.get("dimension")
        if not isinstance(dim, int) or isinstance(dim, bool) or dim < 1 or dim > MAX_VECTOR_DIMENSION:
            raise SchemaValidationError(
                f"Vector field '{name}' requires integer 'dimension' between 1 and {MAX_VECTOR_DIMENSION}."
            )
        nullable = field.get("nullable", False)
        arrow_type = pa.list_(pa.float32(), dim)
    elif ftype in VALID_SCALAR_TYPES:
        if "dimension" in field:
            raise SchemaValidationError(f"Non-vector field '{name}' must not declare 'dimension'.")
        nullable = field.get("nullable", False if name == "id" else True)
        arrow_type = VALID_SCALAR_TYPES[ftype]
    else:
        raise SchemaValidationError(f"Unsupported field type '{ftype}' for field '{name}'.")
    if not isinstance(nullable, bool):
        raise SchemaValidationError(f"Field '{name}' nullable must be a boolean.")
    return name, ftype, pa.field(name, arrow_type, nullable=nullable)


def _validate_indexes(indexes: Any, field_types: Dict[str, str]) -> List[Dict[str, Any]]:
    if indexes is None:
        return []
    if not isinstance(indexes, list):
        raise SchemaValidationError("'indexes' must be a JSON array.")
    validated: List[Dict[str, Any]] = []
    for idx in indexes:
        if not isinstance(idx, dict):
            raise SchemaValidationError("Each index entry must be a JSON object.")
        _reject_extra_keys(idx, ALLOWED_INDEX_KEYS, "index")
        kind = idx.get("kind")
        column = idx.get("column")
        metric = idx.get("metric", "cosine")
        replace = idx.get("replace", True)
        if kind not in VALID_INDEX_KINDS:
            raise SchemaValidationError(f"Invalid index kind: {kind!r}")
        if not isinstance(column, str) or column not in field_types:
            raise SchemaValidationError(f"Index column '{column}' is not declared in 'fields'.")
        if kind == "fts" and field_types[column] != "string":
            raise SchemaValidationError(f"FTS index column '{column}' must have type 'string'.")
        if kind == "vector" and field_types[column] != "vector":
            raise SchemaValidationError(f"Vector index column '{column}' must have type 'vector'.")
        if metric not in VALID_METRICS:
            raise SchemaValidationError(f"Invalid vector metric: {metric!r}")
        if not isinstance(replace, bool):
            raise SchemaValidationError("'replace' must be a boolean.")
        validated.append({"kind": kind, "column": column, "metric": metric, "replace": replace})
    return validated


def parse_declarative_schema(schema_path: Path) -> Tuple[str, pa.Schema, List[Dict[str, Any]]]:
    """Load and validate a portable declarative JSON table schema."""
    if not schema_path.is_file():
        raise SchemaValidationError(f"Schema file not found: {schema_path}")
    try:
        raw = json.loads(schema_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise SchemaValidationError(f"Invalid JSON in {schema_path}: {exc}") from exc

    if not isinstance(raw, dict):
        raise SchemaValidationError("Schema root must be a JSON object.")
    _reject_extra_keys(raw, ALLOWED_ROOT_KEYS, "schema root")

    if "description" in raw and not isinstance(raw["description"], str):
        raise SchemaValidationError("'description' must be a string.")

    table_name = raw.get("table_name")
    if not isinstance(table_name, str) or not TABLE_NAME_RE.match(table_name):
        raise SchemaValidationError(f"Invalid 'table_name': {table_name!r}")

    fields_raw = raw.get("fields")
    if not isinstance(fields_raw, list) or len(fields_raw) == 0:
        raise SchemaValidationError("'fields' must be a non-empty array.")

    arrow_fields: List[pa.Field] = []
    field_types: Dict[str, str] = {}
    for entry in fields_raw:
        fname, ftype, pa_field = _validate_field(entry)
        if fname in field_types:
            raise SchemaValidationError(f"Duplicate field name: '{fname}'")
        field_types[fname] = ftype
        arrow_fields.append(pa_field)

    indexes = _validate_indexes(raw.get("indexes", []), field_types)
    return table_name, pa.schema(arrow_fields), indexes


def _ensure_s3_bucket(params: Dict[str, Any]) -> None:
    try:
        import boto3
        from botocore.config import Config
        from botocore.exceptions import ClientError
    except ImportError:
        print(
            "Warning: boto3 is not installed; skipping bucket auto-creation and verifying URI directly.",
            file=sys.stderr,
        )
        return

    client_kwargs: Dict[str, Any] = {"region_name": params["region"]}
    if params["path_style_access"]:
        client_kwargs["config"] = Config(s3={"addressing_style": "path"})
    if params["endpoint"]:
        client_kwargs["endpoint_url"] = params["endpoint"]
    if params["access_key_id"] and params["secret_access_key"]:
        client_kwargs["aws_access_key_id"] = params["access_key_id"]
        client_kwargs["aws_secret_access_key"] = params["secret_access_key"]
    if params.get("session_token"):
        client_kwargs["aws_session_token"] = params["session_token"]

    s3 = boto3.client("s3", **client_kwargs)
    bucket = params["bucket"]
    try:
        s3.head_bucket(Bucket=bucket)
    except ClientError as exc:
        code = str(exc.response.get("Error", {}).get("Code", ""))
        if code in {"404", "NoSuchBucket", "NotFound"}:
            create_kwargs: Dict[str, Any] = {"Bucket": bucket}
            if params["region"] != "us-east-1" and not params["endpoint"]:
                create_kwargs["CreateBucketConfiguration"] = {"LocationConstraint": params["region"]}
            s3.create_bucket(**create_kwargs)
        else:
            raise


def _connect_db(params: Dict[str, Any]) -> Any:
    return lancedb.connect(params["uri"], storage_options=params["storage_options"])


def _list_table_indexes(table: Any) -> List[Dict[str, Any]]:
    if not hasattr(table, "list_indices"):
        return []
    raw_indices = table.list_indices()
    summaries: List[Dict[str, Any]] = []
    for idx in raw_indices:
        if isinstance(idx, dict):
            summaries.append(
                {
                    "name": str(idx.get("name", "")),
                    "columns": list(idx.get("columns") or []),
                    "index_type": str(idx.get("index_type", "")),
                }
            )
        else:
            summaries.append(
                {
                    "name": str(getattr(idx, "name", idx)),
                    "columns": list(getattr(idx, "columns", None) or []),
                    "index_type": str(getattr(idx, "index_type", "")),
                }
            )
    return summaries


def _resolve_params_or_exit() -> Tuple[Optional[Dict[str, Any]], int]:
    try:
        return resolve_lancedb_connection_params(), 0
    except Exception as exc:
        print(f"Configuration error: {exc}", file=sys.stderr)
        return None, 1


def cmd_ensure_storage(args: argparse.Namespace) -> int:
    params, rc = _resolve_params_or_exit()
    if rc != 0 or params is None:
        return rc
    uri = params["uri"]
    try:
        if "://" in uri and not uri.startswith("s3://"):
            raise ValueError(f"Unsupported URI scheme in '{uri}'. Expected 's3://' or a local filesystem path.")
        if uri.startswith("s3://"):
            _ensure_s3_bucket(params)
        else:
            Path(uri).mkdir(parents=True, exist_ok=True)
        db = _connect_db(params)
        tables = list_table_names(db)
    except Exception as exc:
        print(f"Error ensuring LanceDB storage at '{uri}': {exc}", file=sys.stderr)
        return 1

    payload = {"uri": uri, "bucket": params["bucket"], "status": "ready", "table_count": len(tables)}
    if args.json_output:
        print(json.dumps(payload, indent=2))
    else:
        print(f"✓ LanceDB storage ready at {uri} ({len(tables)} table(s))")
    return 0


def cmd_create_table(args: argparse.Namespace) -> int:
    try:
        schema_table_name, arrow_schema, _ = parse_declarative_schema(Path(args.schema))
    except SchemaValidationError as exc:
        print(f"Schema validation error: {exc}", file=sys.stderr)
        return 2

    table_name = args.table or schema_table_name
    if not TABLE_NAME_RE.match(table_name):
        print(f"Schema validation error: invalid table name '{table_name}'", file=sys.stderr)
        return 2

    params, rc = _resolve_params_or_exit()
    if rc != 0 or params is None:
        return rc
    try:
        db = _connect_db(params)
        existing = list_table_names(db)
        if table_name in existing:
            if args.mode == "exist_ok":
                payload = {"table_name": table_name, "uri": params["uri"], "status": "exists"}
                print(json.dumps(payload, indent=2) if args.json_output else f"✓ Table '{table_name}' already exists.")
                return 0
            if args.mode == "create":
                print(f"Error: Table '{table_name}' already exists. Use --mode overwrite or exist_ok.", file=sys.stderr)
                return 1
        lancedb_mode = "overwrite" if args.mode == "overwrite" else "create"
        db.create_table(table_name, schema=arrow_schema, mode=lancedb_mode)
    except Exception as exc:
        print(f"Error creating table '{table_name}': {exc}", file=sys.stderr)
        return 1

    payload = {"table_name": table_name, "uri": params["uri"], "status": "created", "mode": args.mode}
    print(json.dumps(payload, indent=2) if args.json_output else f"✓ Created LanceDB table '{table_name}' at {params['uri']}")
    return 0


def cmd_list_tables(args: argparse.Namespace) -> int:
    params, rc = _resolve_params_or_exit()
    if rc != 0 or params is None:
        return rc
    try:
        db = _connect_db(params)
        names = sorted(list_table_names(db))
        summaries: List[Dict[str, Any]] = []
        for name in names:
            tbl = db.open_table(name)
            indices = _list_table_indexes(tbl)
            summaries.append(
                {
                    "table_name": name,
                    "row_count": int(tbl.count_rows()),
                    "version": int(getattr(tbl, "version", 0)),
                    "indexes": [idx["name"] for idx in indices],
                }
            )
    except Exception as exc:
        print(f"Error listing LanceDB tables at '{params['uri']}': {exc}", file=sys.stderr)
        return 1

    payload = {"uri": params["uri"], "tables": summaries}
    if args.json_output:
        print(json.dumps(payload, indent=2))
    else:
        print(f"LanceDB URI: {params['uri']} ({len(summaries)} table(s))")
        for item in summaries:
            idx_str = ", ".join(item["indexes"]) if item["indexes"] else "none"
            print(f"  - {item['table_name']}: rows={item['row_count']}, version={item['version']}, indexes=[{idx_str}]")
    return 0


def cmd_inspect_table(args: argparse.Namespace) -> int:
    params, rc = _resolve_params_or_exit()
    if rc != 0 or params is None:
        return rc
    try:
        db = _connect_db(params)
        if args.table not in list_table_names(db):
            print(f"Error: Table '{args.table}' not found at '{params['uri']}'.", file=sys.stderr)
            return 1
        tbl = db.open_table(args.table)
        schema_summary = [
            {"name": f.name, "type": str(f.type), "nullable": f.nullable}
            for f in tbl.schema
        ]
        payload = {
            "table_name": args.table,
            "uri": params["uri"],
            "row_count": int(tbl.count_rows()),
            "version": int(getattr(tbl, "version", 0)),
            "schema": schema_summary,
            "indexes": _list_table_indexes(tbl),
        }
    except Exception as exc:
        print(f"Error inspecting table '{args.table}': {exc}", file=sys.stderr)
        return 1

    if args.json_output:
        print(json.dumps(payload, indent=2))
    else:
        print(f"Table: {payload['table_name']} ({payload['uri']})")
        print(f"Rows: {payload['row_count']} | Version: {payload['version']}")
        print("Schema:")
        for field in payload["schema"]:
            print(f"  - {field['name']}: {field['type']} (nullable={field['nullable']})")
        print(f"Indexes: {len(payload['indexes'])}")
        for idx in payload["indexes"]:
            print(f"  - {idx['name']} ({idx['index_type']}) on {idx['columns']}")
    return 0


def cmd_create_index(args: argparse.Namespace) -> int:
    params, rc = _resolve_params_or_exit()
    if rc != 0 or params is None:
        return rc
    try:
        db = _connect_db(params)
        if args.table not in list_table_names(db):
            print(f"Error: Table '{args.table}' not found at '{params['uri']}'.", file=sys.stderr)
            return 1
        tbl = db.open_table(args.table)
        col_names = {f.name for f in tbl.schema}
        if args.column not in col_names:
            print(f"Error: Column '{args.column}' does not exist on table '{args.table}'.", file=sys.stderr)
            return 1
        row_count = int(tbl.count_rows())

        if args.kind == "fts":
            tbl.create_fts_index(args.column, replace=args.replace)
            status = "created"
        else:
            if row_count < MIN_VECTOR_INDEX_ROWS:
                msg = (
                    f"Table '{args.table}' has {row_count} row(s) (< {MIN_VECTOR_INDEX_ROWS}); "
                    "skipping IVF_PQ index creation and using brute-force flat scan."
                )
                print(f"Warning: {msg}", file=sys.stderr)
                status = "skipped_flat_scan"
            else:
                tbl.create_index(
                    metric=args.metric,
                    vector_column_name=args.column,
                    replace=args.replace,
                )
                status = "created"
    except Exception as exc:
        print(f"Error creating {args.kind} index on '{args.table}.{args.column}': {exc}", file=sys.stderr)
        return 1

    payload = {
        "table_name": args.table,
        "kind": args.kind,
        "column": args.column,
        "status": status,
    }
    print(json.dumps(payload, indent=2) if args.json_output else f"✓ {args.kind} index on '{args.table}.{args.column}': {status}")
    return 0


def cmd_compact_table(args: argparse.Namespace) -> int:
    try:
        result = compact_tables(
            target_table=args.table,
            older_than_days=args.older_than_days,
            skip_missing=False,
        )
    except Exception as exc:
        print(f"Error compacting LanceDB table(s): {exc}", file=sys.stderr)
        return 1

    if args.json_output:
        print(json.dumps(result, indent=2))
    else:
        for item in result["tables"]:
            if item["status"] == "error":
                print(f"✗ {item['table_name']}: {item['error']}", file=sys.stderr)
            else:
                print(
                    f"✓ {item['table_name']}: {item['status']} "
                    f"(rows: {item['row_count_before']} -> {item['row_count_after']})"
                )
    return 1 if result.get("has_errors") else 0


def cmd_drop_table(args: argparse.Namespace) -> int:
    params, rc = _resolve_params_or_exit()
    if rc != 0 or params is None:
        return rc
    try:
        db = _connect_db(params)
        existing = list_table_names(db)
        if args.table not in existing:
            if args.if_exists:
                payload = {"table_name": args.table, "status": "not_found_skipped"}
                print(json.dumps(payload, indent=2) if args.json_output else f"Table '{args.table}' does not exist; skipped.")
                return 0
            print(f"Error: Table '{args.table}' not found at '{params['uri']}'.", file=sys.stderr)
            return 1
        db.drop_table(args.table)
    except Exception as exc:
        print(f"Error dropping table '{args.table}': {exc}", file=sys.stderr)
        return 1

    payload = {"table_name": args.table, "status": "dropped"}
    print(json.dumps(payload, indent=2) if args.json_output else f"✓ Dropped LanceDB table '{args.table}'.")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Managed LanceDB Operational CLI (kubo-datastack)")
    sub = parser.add_subparsers(dest="command", required=True)

    p_ensure = sub.add_parser("ensure-storage", help="Idempotently provision/verify LanceDB bucket and URI")
    p_ensure.add_argument("--json", action="store_true", dest="json_output")
    p_ensure.set_defaults(func=cmd_ensure_storage)

    p_create = sub.add_parser("create-table", help="Create a table from a declarative JSON schema file")
    p_create.add_argument("--schema", required=True, help="Path to declarative JSON schema file")
    p_create.add_argument("--table", default=None, help="Optional override table name")
    p_create.add_argument("--mode", default="create", choices=["create", "overwrite", "exist_ok"])
    p_create.add_argument("--json", action="store_true", dest="json_output")
    p_create.set_defaults(func=cmd_create_table)

    p_list = sub.add_parser("list-tables", help="List managed LanceDB tables with row counts and index status")
    p_list.add_argument("--json", action="store_true", dest="json_output")
    p_list.set_defaults(func=cmd_list_tables)

    p_inspect = sub.add_parser("inspect-table", help="Inspect schema, row count, version, and indexes of a table")
    p_inspect.add_argument("--table", required=True)
    p_inspect.add_argument("--json", action="store_true", dest="json_output")
    p_inspect.set_defaults(func=cmd_inspect_table)

    p_index = sub.add_parser("create-index", help="Create or refresh an FTS or vector index")
    p_index.add_argument("--table", required=True)
    p_index.add_argument("--kind", required=True, choices=["fts", "vector"])
    p_index.add_argument("--column", required=True)
    p_index.add_argument("--metric", default="cosine", choices=["cosine", "l2", "dot"])
    p_index.add_argument("--replace", action=argparse.BooleanOptionalAction, default=True)
    p_index.add_argument("--json", action="store_true", dest="json_output")
    p_index.set_defaults(func=cmd_create_index)

    p_compact = sub.add_parser("compact-table", help="Compact fragments and prune expired table versions")
    p_compact.add_argument("--table", default=None)
    p_compact.add_argument("--older-than-days", type=int, default=None)
    p_compact.add_argument("--json", action="store_true", dest="json_output")
    p_compact.set_defaults(func=cmd_compact_table)

    p_drop = sub.add_parser("drop-table", help="Drop a managed LanceDB table")
    p_drop.add_argument("--table", required=True)
    p_drop.add_argument("--if-exists", action="store_true")
    p_drop.add_argument("--json", action="store_true", dest="json_output")
    p_drop.set_defaults(func=cmd_drop_table)

    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
