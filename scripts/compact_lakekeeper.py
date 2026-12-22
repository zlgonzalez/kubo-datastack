#!/usr/bin/env python3
"""
Full Apache Iceberg compaction & dangling delete-file cleanup for Lakekeeper.

RisingWave's `VACUUM FULL` merges data files, but leaves old equality/position
delete files referenced in Iceberg snapshots (which Lakekeeper flags as critical
table health issues), and only touches tables that currently have active sinks.

This script compacts every table in Lakekeeper's namespace that has >1 data file
or >0 delete files by:
  1. Reading the spec-correct live rows via DuckDB (applying all position &
     equality deletes during Merge-on-Read).
  2. Aligning the resulting Arrow table to the Iceberg table's exact Arrow schema.
  3. Atomically committing `table.overwrite(...)` via PyIceberg so the new
     snapshot has 1 clean data file and 0 delete files.
"""

import argparse
from datetime import datetime, timedelta, timezone
import os
import sys
from typing import Optional

import duckdb
import pyarrow as pa
from pyiceberg.catalog.rest import RestCatalog
from pyiceberg.io import load_file_io
from pyiceberg.io.pyarrow import schema_to_pyarrow
from pyiceberg.manifest import ManifestContent

ROOT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))


def load_env_defaults() -> None:
    env_file = os.path.join(ROOT_DIR, ".env")
    if os.path.exists(env_file):
        with open(env_file, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    k, v = line.split("=", 1)
                    if k not in os.environ:
                        os.environ[k] = v.strip().strip("'\"")


def get_config() -> dict:
    load_env_defaults()
    in_docker = os.path.exists("/.dockerenv")
    default_lk_uri = (
        "http://lakekeeper:8181/catalog"
        if in_docker
        else "http://localhost:8181/catalog"
    )
    default_s3_endpoint = (
        "http://minio:9000" if in_docker else "http://localhost:9000"
    )
    return {
        "lakekeeper_uri": os.getenv(
            "COMPACT_LAKEKEEPER_URI",
            os.getenv("LAKEKEEPER_URI", default_lk_uri)
            if in_docker
            else f"{os.getenv('LAKEKEEPER_ADMIN_URL', 'http://localhost:8181').rstrip('/')}/catalog",
        ),
        "warehouse": os.getenv("LAKEKEEPER_WAREHOUSE", "lakehouse"),
        "namespace": os.getenv("LAKEKEEPER_NAMESPACE", "lakehouse"),
        "s3_endpoint": (
            os.getenv("S3_ENDPOINT", default_s3_endpoint)
            if in_docker
            else os.getenv("LAKEKEEPER_S3_ENDPOINT", default_s3_endpoint)
        ).rstrip("/"),
        "s3_region": os.getenv("S3_REGION", "us-east-1"),
        "aws_access_key_id": os.getenv("AWS_ACCESS_KEY_ID", "minioadmin"),
        "aws_secret_access_key": os.getenv("AWS_SECRET_ACCESS_KEY", "minioadmin"),
        "s3_path_style": os.getenv("S3_PATH_STYLE_ACCESS", "true").lower() == "true",
    }


def make_catalog(cfg: dict) -> RestCatalog:
    return RestCatalog(
        name="lakekeeper",
        **{
            "uri": cfg["lakekeeper_uri"],
            "warehouse": cfg["warehouse"],
            "s3.endpoint": cfg["s3_endpoint"],
            "s3.region": cfg["s3_region"],
            "s3.access-key-id": cfg["aws_access_key_id"],
            "s3.secret-access-key": cfg["aws_secret_access_key"],
            "s3.path-style-access": "true" if cfg["s3_path_style"] else "false",
            "py-io-impl": "pyiceberg.io.pyarrow.PyArrowFileIO",
        },
    )


def _sql_lit(value: str) -> str:
    return value.replace("'", "''")


def make_duckdb(cfg: dict) -> duckdb.DuckDBPyConnection:
    con = duckdb.connect()
    for ext in ("httpfs", "iceberg"):
        con.execute(f"INSTALL {ext}; LOAD {ext};")
    endpoint_no_scheme = cfg["s3_endpoint"].replace("https://", "").replace("http://", "")
    use_ssl = "true" if cfg["s3_endpoint"].startswith("https://") else "false"
    url_style = "path" if cfg["s3_path_style"] else "vhost"
    con.execute(
        f"""
        CREATE SECRET (
            TYPE S3,
            KEY_ID '{_sql_lit(cfg["aws_access_key_id"])}',
            SECRET '{_sql_lit(cfg["aws_secret_access_key"])}',
            ENDPOINT '{_sql_lit(endpoint_no_scheme)}',
            URL_STYLE '{url_style}',
            USE_SSL {use_ssl},
            REGION '{_sql_lit(cfg["s3_region"])}'
        );
        """
    )
    con.execute(
        f"""
        ATTACH '{_sql_lit(cfg["warehouse"])}' AS lk (
            TYPE ICEBERG,
            ENDPOINT '{_sql_lit(cfg["lakekeeper_uri"])}',
            AUTHORIZATION_TYPE 'none',
            ACCESS_DELEGATION_MODE 'none'
        );
        """
    )
    return con


def align_arrow_to_iceberg(arrow_tbl: pa.Table, iceberg_schema) -> pa.Table:
    target_schema = schema_to_pyarrow(iceberg_schema)
    cols = []
    for field in target_schema:
        col = arrow_tbl[field.name]
        if col.type != field.type:
            col = col.cast(field.type, safe=False)
        cols.append(col)
    return pa.Table.from_arrays(cols, schema=target_schema)


def _ensure_container_io(tbl, cfg: dict) -> None:
    # Lakekeeper vends `http://minio.localhost:9000/` for browser UI previews,
    # which Debian/glibc inside containers resolves to 127.0.0.1 instead of
    # Docker DNS. Override FileIO to use the container-reachable S3_ENDPOINT.
    if tbl.io.properties.get("s3.endpoint", "").rstrip("/") != cfg["s3_endpoint"]:
        io_props = dict(tbl.io.properties)
        io_props["s3.endpoint"] = cfg["s3_endpoint"]
        tbl.io = load_file_io(io_props, tbl.metadata_location)


def parse_retention_days(cli_value: Optional[int] = None) -> int:
    """Parse and validate RETENTION_DAYS (>= 0 integer); exit 2 on invalid input."""
    raw = cli_value if cli_value is not None else os.getenv("RETENTION_DAYS", "7")
    try:
        if isinstance(raw, bool):
            raise ValueError("boolean not allowed")
        val = int(str(raw).strip())
    except ValueError:
        print(f"ERROR: Invalid RETENTION_DAYS '{raw}': must be a non-negative integer.", file=sys.stderr)
        sys.exit(2)
    if val < 0:
        print(f"ERROR: Invalid RETENTION_DAYS '{val}': must be >= 0.", file=sys.stderr)
        sys.exit(2)
    return val


def compute_retention_cutoff(retention_days: int, now: Optional[datetime] = None) -> datetime:
    """Return UTC cutoff timestamp (now - retention_days)."""
    ref = now if now is not None else datetime.now(timezone.utc)
    return ref - timedelta(days=retention_days)


def has_expired_snapshots(snapshots, current_snapshot_id: int, cutoff: datetime) -> bool:
    """Return True if at least one non-current snapshot predates cutoff."""
    cutoff_ms = int(cutoff.timestamp() * 1000)
    return any(
        s.snapshot_id != current_snapshot_id and s.timestamp_ms < cutoff_ms
        for s in snapshots
    )


def compact_tables(
    target_table: Optional[str] = None,
    dry_run: bool = False,
    retention_days: Optional[int] = None,
) -> int:
    cfg = get_config()
    eff_retention_days = parse_retention_days(retention_days)
    cutoff = compute_retention_cutoff(eff_retention_days)
    catalog = make_catalog(cfg)
    namespaces = sorted(".".join(ns) for ns in catalog.list_namespaces())

    if not namespaces:
        print("No namespaces found in Lakekeeper warehouse.")
        return 0

    all_tables = []
    for ns in namespaces:
        for t in catalog.list_tables(ns):
            all_tables.append((ns, t[-1]))
    all_tables.sort()

    if target_table:
        if "." in target_table:
            target_ns, target_name = target_table.split(".", 1)
            selected = [
                (ns, n)
                for ns, n in all_tables
                if ns == target_ns and n in (target_name, f"{target_name}_lakehouse")
            ]
        else:
            selected = [
                (ns, n)
                for ns, n in all_tables
                if n in (target_table, f"{target_table}_lakehouse")
            ]
        if not selected:
            print(f"Table '{target_table}' not found in Lakekeeper warehouse '{cfg['warehouse']}'.")
            return 1
    else:
        selected = all_tables

    if not selected:
        print(f"No tables found in Lakekeeper warehouse '{cfg['warehouse']}'.")
        return 0

    con: Optional[duckdb.DuckDBPyConnection] = None
    compacted = 0
    skipped = 0
    failed = 0

    try:
        for namespace, name in selected:
            ident = (namespace, name)
            try:
                tbl = catalog.load_table(ident)
                _ensure_container_io(tbl, cfg)
                snap = tbl.current_snapshot()
                if snap is None:
                    skipped += 1
                    continue

                props = snap.summary.additional_properties if snap.summary else {}
                data_files = int(props.get("total-data-files", 0))
                delete_files = int(props.get("total-delete-files", 0))
                manifests = snap.manifests(tbl.io)
                delete_manifests = sum(1 for m in manifests if m.content == ManifestContent.DELETES)
                snap_count = len(tbl.metadata.snapshots)

                needs_compact = data_files > 1 or delete_files > 0 or delete_manifests > 0
                needs_expire = has_expired_snapshots(tbl.metadata.snapshots, snap.snapshot_id, cutoff)

                if not needs_compact and not needs_expire:
                    skipped += 1
                    continue

                if dry_run:
                    print(
                        f"[dry-run] Would maintain {namespace}.{name} "
                        f"(data={data_files}, del={delete_files}, del_manifests={delete_manifests}, "
                        f"snaps={snap_count}, retention_days={eff_retention_days})"
                    )
                    continue

                if needs_compact:
                    if con is None:
                        con = make_duckdb(cfg)

                    print(
                        f"[*] Compacting {namespace}.{name} "
                        f"(data={data_files}, del={delete_files}, del_manifests={delete_manifests})..."
                    )
                    rel = con.sql(f'SELECT * FROM lk."{namespace}"."{name}"')  # nosec B608 -- namespace/name come from PyIceberg catalog metadata
                    raw_arrow = rel.to_arrow_table() if hasattr(rel, "to_arrow_table") else rel.fetch_arrow_table()
                    aligned = align_arrow_to_iceberg(raw_arrow, tbl.schema())
                    row_count = aligned.num_rows

                    # Zero out stale delete-file counters inherited from RisingWave's
                    # VACUUM FULL / upsert snapshots (which drop delete manifests
                    # without decrementing summary totals).
                    snap_props = {}
                    if delete_files > 0:
                        snap_props["removed-delete-files"] = str(delete_files)
                    pos_deletes = int(props.get("total-position-deletes", 0))
                    if pos_deletes > 0:
                        snap_props["removed-position-deletes"] = str(pos_deletes)
                    eq_deletes = int(props.get("total-equality-deletes", 0))
                    if eq_deletes > 0:
                        snap_props["removed-equality-deletes"] = str(eq_deletes)

                    tbl.overwrite(aligned, snapshot_properties=snap_props)
                    tbl.refresh()
                    _ensure_container_io(tbl, cfg)
                    new_snap = tbl.current_snapshot()
                    new_props = new_snap.summary.additional_properties if new_snap and new_snap.summary else {}
                    new_data = int(new_props.get("total-data-files", 0))
                    new_del = int(new_props.get("total-delete-files", 0))
                    print(
                        f"✓ Compacted {namespace}.{name}: {row_count} live rows | "
                        f"data {data_files}->{new_data}, del {delete_files}->{new_del}"
                    )

                cur_snap = tbl.current_snapshot()
                if cur_snap is not None and has_expired_snapshots(tbl.metadata.snapshots, cur_snap.snapshot_id, cutoff):
                    before_snaps = len(tbl.metadata.snapshots)
                    tbl.maintenance.expire_snapshots().older_than(cutoff).commit()
                    tbl.refresh()
                    _ensure_container_io(tbl, cfg)
                    after_snaps = len(tbl.metadata.snapshots)
                    print(
                        f"✓ Expired snapshots older than {eff_retention_days}d for {namespace}.{name}: "
                        f"snaps {before_snaps}->{after_snaps}"
                    )

                compacted += 1
            except Exception as e:
                print(f"✗ Failed to compact {namespace}.{name}: {e}", file=sys.stderr)
                failed += 1
    finally:
        if con is not None:
            con.close()

    print(
        f"Lakekeeper compaction summary: {compacted} compacted, "
        f"{skipped} already clean/empty, {failed} failed."
    )
    return 1 if failed else 0


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Compact Lakekeeper Iceberg tables and clear dangling delete files"
    )
    parser.add_argument("--table", default=None, help="Specific table name to compact")
    parser.add_argument("--dry-run", action="store_true", help="Only list tables needing compaction")
    parser.add_argument(
        "--retention-days",
        type=int,
        default=None,
        help="Snapshot retention window in days (defaults to RETENTION_DAYS env or 7)",
    )
    args = parser.parse_args()
    sys.exit(
        compact_tables(
            target_table=args.table,
            dry_run=args.dry_run,
            retention_days=args.retention_days,
        )
    )


if __name__ == "__main__":
    main()
