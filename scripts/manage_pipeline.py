#!/usr/bin/env python3
"""
Generic Pipeline Manager for PostgreSQL CDC -> RisingWave -> Apache Iceberg (Lakekeeper)
Introspects arbitrary application tables in PostgreSQL and dynamically generates
and configures RisingWave CDC source tables and Iceberg sinks.
"""

import os
import re
import sys
import argparse
import subprocess
import json
import urllib.request
import urllib.error
from typing import List, Dict, Optional, Tuple

PG_IDENT_RE = re.compile(r"^[a-zA-Z_][a-zA-Z0-9_]{0,62}$")


def validate_identifier(value: str, label: str = "identifier") -> str:
    """Strictly validate a PostgreSQL/RisingWave SQL identifier to prevent injection."""
    if not isinstance(value, str) or not PG_IDENT_RE.match(value):
        raise ValueError(
            f"Invalid PostgreSQL {label} '{value}': must match ^[a-zA-Z_][a-zA-Z0-9_]{{0,62}}$"
        )
    return value


def parse_allowlist(
    allowlist_csv: Optional[str] = None,
    allowlist_file: Optional[str] = None,
) -> List[Tuple[str, str]]:
    """Parse explicit non-PHI `schema.table` allowlist from CSV string and/or file."""
    raw_entries: List[str] = []
    if allowlist_csv:
        for item in allowlist_csv.split(","):
            item = item.strip()
            if item:
                raw_entries.append(item)
    if allowlist_file:
        with open(allowlist_file, "r", encoding="utf-8") as fh:
            for line in fh:
                cleaned = line.split("#", 1)[0].strip()
                if cleaned:
                    raw_entries.append(cleaned)

    parsed: List[Tuple[str, str]] = []
    seen = set()
    for entry in raw_entries:
        if "." not in entry or entry.count(".") != 1:
            raise ValueError(
                f"Allowlist entry '{entry}' must be schema-qualified as 'schema.table'"
            )
        schema_name, table_name = (part.strip() for part in entry.split(".", 1))
        validate_identifier(schema_name, "schema")
        validate_identifier(table_name, "table")
        pair = (schema_name, table_name)
        if pair not in seen:
            seen.add(pair)
            parsed.append(pair)
    return parsed

# Type mapping dictionary: PostgreSQL -> RisingWave Source SQL Type
PG_TO_RW_TYPE_MAP = {
    "varchar": "VARCHAR",
    "character varying": "VARCHAR",
    "text": "VARCHAR",
    "char": "VARCHAR",
    "character": "VARCHAR",
    "bpchar": "VARCHAR",
    "uuid": "VARCHAR",
    "citext": "VARCHAR",
    "int2": "SMALLINT",
    "smallint": "SMALLINT",
    "smallserial": "SMALLINT",
    "int4": "INT",
    "integer": "INT",
    "serial": "INT",
    "int8": "BIGINT",
    "bigint": "BIGINT",
    "bigserial": "BIGINT",
    "numeric": "NUMERIC",
    "decimal": "NUMERIC",
    "real": "REAL",
    "float4": "REAL",
    "double precision": "DOUBLE PRECISION",
    "float8": "DOUBLE PRECISION",
    "bool": "BOOLEAN",
    "boolean": "BOOLEAN",
    "date": "DATE",
    "time": "TIME",
    "time without time zone": "TIME",
    "timestamp": "TIMESTAMP",
    "timestamp without time zone": "TIMESTAMP",
    "timestamptz": "TIMESTAMPTZ",
    "timestamp with time zone": "TIMESTAMPTZ",
    "json": "JSONB",
    "jsonb": "JSONB",
    "bytea": "BYTEA",
}

ROOT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

def load_env_defaults():
    env_file = os.path.join(ROOT_DIR, ".env")
    if os.path.exists(env_file):
        with open(env_file, "r") as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    k, v = line.split("=", 1)
                    if k not in os.environ:
                        os.environ[k] = v.strip().strip("'\"")

def get_config():
    load_env_defaults()
    return {
        "pg_user": os.getenv("POSTGRES_USER", "postgres"),
        "pg_password": os.getenv("POSTGRES_PASSWORD", "postgres"),
        "pg_db": os.getenv("POSTGRES_DB", "oltp"),
        "pg_host": "postgres",
        "pg_port": "5432",
        "s3_endpoint": os.getenv("S3_ENDPOINT", "http://minio:9000"),
        "s3_bucket": os.getenv("S3_BUCKET", "warehouse"),
        "s3_region": os.getenv("S3_REGION", "us-east-1"),
        "aws_access_key_id": os.getenv("AWS_ACCESS_KEY_ID", "minioadmin"),
        "aws_secret_access_key": os.getenv("AWS_SECRET_ACCESS_KEY", "minioadmin"),
        "s3_path_style_access": os.getenv("S3_PATH_STYLE_ACCESS", "true"),
        # Endpoint stored in the Lakekeeper warehouse storage profile. It is
        # vended to every catalog client, including the Lakekeeper UI's
        # in-browser DuckDB-WASM previews, so it must be resolvable both inside
        # the Docker network and from the host browser. `*.localhost` names are
        # resolved to loopback by browsers and to MinIO via a Docker alias.
        "lakekeeper_s3_endpoint": os.getenv(
            "LAKEKEEPER_S3_ENDPOINT", os.getenv("S3_ENDPOINT", "http://minio:9000")
        ),
        "lakekeeper_uri": os.getenv("LAKEKEEPER_URI", "http://lakekeeper:8181/catalog"),
        "lakekeeper_warehouse": os.getenv("LAKEKEEPER_WAREHOUSE", "lakehouse"),
        "lakekeeper_admin_url": os.getenv("LAKEKEEPER_ADMIN_URL", "http://localhost:8181"),
        "rw_host": "risingwave",
        "rw_port": "4566",
        "rw_db": "dev",
        "rw_user": "root",
        "rw_background_ddl": os.getenv("RW_BACKGROUND_DDL", "true").lower() == "true",
        "rw_streaming_parallelism": os.getenv("RW_STREAMING_PARALLELISM", "").strip(),
    }

def run_pg_query(sql: str) -> str:
    cfg = get_config()
    cmd = [
        "docker", "compose", "exec", "-T", "postgres",
        "env", f"PGPASSWORD={cfg['pg_password']}",
        "psql", "-U", cfg["pg_user"], "-d", cfg["pg_db"],
        "-t", "-A", "-c", sql
    ]
    res = subprocess.run(cmd, cwd=ROOT_DIR, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"PostgreSQL query failed: {res.stderr.strip()}\nSQL: {sql}")
    return res.stdout.strip()

def run_rw_query(sql: str) -> str:
    cfg = get_config()
    cmd = [
        "docker", "compose", "exec", "-T", "postgres",
        "psql", "-h", cfg["rw_host"], "-p", cfg["rw_port"],
        "-U", cfg["rw_user"], "-d", cfg["rw_db"],
        "-t", "-A", "-c", sql
    ]
    res = subprocess.run(cmd, cwd=ROOT_DIR, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"RisingWave query failed: {res.stderr.strip()}\nSQL: {sql}")
    return res.stdout.strip()

def map_column_type(data_type: str, udt_name: str) -> str:
    dt = data_type.lower()
    udt = udt_name.lower()
    if dt in PG_TO_RW_TYPE_MAP:
        return PG_TO_RW_TYPE_MAP[dt]
    if udt in PG_TO_RW_TYPE_MAP:
        return PG_TO_RW_TYPE_MAP[udt]
    return "VARCHAR"

def introspect_table(table_name: str, schema: str = "public") -> Dict:
    validate_identifier(schema, "schema")
    validate_identifier(table_name, "table")
    # 1. Query Columns
    col_sql = f"""
    SELECT 
        c.column_name, 
        c.data_type, 
        c.udt_name,
        c.is_nullable,
        CASE WHEN pk.column_name IS NOT NULL THEN 'YES' ELSE 'NO' END AS is_pk
    FROM information_schema.columns c
    LEFT JOIN (
        SELECT kcu.column_name
        FROM information_schema.table_constraints tc
        JOIN information_schema.key_column_usage kcu 
          ON tc.constraint_name = kcu.constraint_name 
         AND tc.table_schema = kcu.table_schema
        WHERE tc.constraint_type = 'PRIMARY KEY'
          AND tc.table_schema = '{schema}'
          AND tc.table_name = '{table_name}'
    ) pk ON c.column_name = pk.column_name
    WHERE c.table_schema = '{schema}' AND c.table_name = '{table_name}'
    ORDER BY c.ordinal_position;
    """  # nosec B608 -- schema and table_name validated by validate_identifier()
    out = run_pg_query(col_sql)
    if not out:
        raise ValueError(f"Table '{schema}.{table_name}' was not found in PostgreSQL.")

    columns = []
    primary_keys = []
    for line in out.splitlines():
        if not line.strip():
            continue
        parts = line.split("|")
        if len(parts) >= 5:
            col_name, dt, udt, _nullable, is_pk = parts[0], parts[1], parts[2], parts[3], parts[4]
            rw_type = map_column_type(dt, udt)
            columns.append({
                "name": col_name,
                "pg_type": dt,
                "rw_type": rw_type,
                "is_pk": (is_pk == "YES")
            })
            if is_pk == "YES":
                primary_keys.append(col_name)

    if not primary_keys:
        raise ValueError(f"Table '{schema}.{table_name}' has no PRIMARY KEY defined. CDC Iceberg upsert requires a primary key.")

    return {
        "schema": schema,
        "table": table_name,
        "columns": columns,
        "primary_keys": primary_keys
    }

_lakekeeper_initialized = False
_shared_source_initialized = False

def _reconcile_warehouse_endpoint(base_url: str, warehouse: Dict, endpoint: str, storage_credential: Dict, is_minio: bool):
    """Make an existing warehouse usable by the Lakekeeper UI's table preview.

    The UI previews tables with DuckDB-WASM in the browser, which needs:
      * an S3 endpoint the browser can resolve (not Docker-internal `minio:9000`)
      * STS-vended credentials (DuckDB-WASM cannot use remote signing)
    Otherwise it fails with a misleading "CORS Error" message.
    """
    profile = {k: v for k, v in (warehouse.get("storage-profile") or {}).items() if v is not None}
    if profile.get("type") != "s3":
        return
    current = (profile.get("endpoint") or "").rstrip("/")
    wanted_sts = is_minio or bool(profile.get("sts-enabled"))
    if current == endpoint and bool(profile.get("sts-enabled")) == wanted_sts:
        return
    profile["endpoint"] = endpoint
    if is_minio:
        profile["sts-enabled"] = True
        profile["flavor"] = "minio"
    payload = {"storage-profile": profile, "storage-credential": storage_credential}
    req = urllib.request.Request(
        f"{base_url}/management/v1/warehouse/{warehouse['id']}/storage",
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with _safe_urlopen(req, timeout=10) as _:
            print(f"✓ Updated Lakekeeper warehouse '{warehouse.get('name')}': endpoint {current} -> {endpoint}, sts-enabled={profile.get('sts-enabled')}")
    except urllib.error.HTTPError as e:
        print(f"Note: Could not update warehouse S3 endpoint: {e} {e.read().decode('utf-8', 'replace')}")

def _safe_urlopen(req_or_url, timeout: int = 5):
    url = req_or_url.full_url if isinstance(req_or_url, urllib.request.Request) else str(req_or_url)
    if not url.startswith(("http://", "https://")):
        raise ValueError(f"Unsupported URL scheme for Lakekeeper request: {url!r}")
    return urllib.request.urlopen(req_or_url, timeout=timeout)  # nosec B310 -- scheme restricted to http/https above


def ensure_warehouse_cli():
    """Bootstrap/create/reconcile the Lakekeeper warehouse (used by `make up`)."""
    import time
    cfg = get_config()
    deadline = time.time() + 60
    while True:
        try:
            with _safe_urlopen(f"{cfg['lakekeeper_admin_url']}/health", timeout=3) as _:
                break
        except Exception:
            if time.time() > deadline:
                print("Note: Lakekeeper not reachable; skipping warehouse setup.")
                return
            time.sleep(2)
    ensure_lakekeeper_warehouse()

def ensure_lakekeeper_warehouse():
    global _lakekeeper_initialized
    if _lakekeeper_initialized:
        return
    cfg = get_config()
    base_url = cfg["lakekeeper_admin_url"]
    wh_name = cfg["lakekeeper_warehouse"]

    # 1. Attempt bootstrap if not yet done
    try:
        req = urllib.request.Request(
            f"{base_url}/management/v1/bootstrap",
            data=json.dumps({"accept-terms-of-use": True}).encode("utf-8"),
            headers={"Content-Type": "application/json"}
        )
        with _safe_urlopen(req, timeout=3) as _:
            pass
    except Exception:
        pass

    endpoint = cfg["lakekeeper_s3_endpoint"].rstrip("/")
    is_minio = "minio" in endpoint
    storage_credential = {
        "type": "s3",
        "credential-type": "access-key",
        "access-key-id": cfg["aws_access_key_id"],
        "secret-access-key": cfg["aws_secret_access_key"]
    }

    # 2. Check existing warehouses and create if absent
    try:
        req = urllib.request.Request(f"{base_url}/management/v1/warehouse")
        with _safe_urlopen(req, timeout=3) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            for w in data.get("warehouses", []):
                if w.get("name") == wh_name:
                    _reconcile_warehouse_endpoint(base_url, w, endpoint, storage_credential, is_minio)
                    _lakekeeper_initialized = True
                    return

        storage_profile = {
            "type": "s3",
            "bucket": cfg["s3_bucket"],
            "region": cfg["s3_region"],
            "endpoint": endpoint,
            "path-style-access": str(cfg["s3_path_style_access"]).lower() == "true",
            # DuckDB-WASM (Lakekeeper UI preview) cannot use remote signing; it
            # needs STS-vended credentials, which MinIO supports natively.
            "sts-enabled": is_minio,
            "flavor": "minio" if is_minio else "aws"
        }
        payload = {
            "warehouse-name": wh_name,
            "storage-profile": storage_profile,
            "storage-credential": storage_credential
        }
        create_req = urllib.request.Request(
            f"{base_url}/management/v1/warehouse",
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"}
        )
        with _safe_urlopen(create_req, timeout=5) as _:
            print(f"✓ Initialized Lakekeeper warehouse '{wh_name}'.")
        _lakekeeper_initialized = True
    except Exception as e:
        print(f"Note: Lakekeeper warehouse setup: {e}")

def ensure_risingwave_shared_source():
    global _shared_source_initialized
    if _shared_source_initialized:
        return
    cfg = get_config()
    rw_source_sql = f"""
    CREATE SOURCE IF NOT EXISTS pg_cdc_source WITH (
        connector = 'postgres-cdc',
        hostname = '{cfg['pg_host']}',
        port = '{cfg['pg_port']}',
        username = '{cfg['pg_user']}',
        password = '{cfg['pg_password']}',
        database.name = '{cfg['pg_db']}',
        slot.name = 'rw_cdc_slot',
        publication.name = 'pg_cdc_publication'
    );
    """
    run_rw_query(rw_source_sql)
    _shared_source_initialized = True

def register_table(
    table_name: str,
    schema: str = "public",
    background_ddl: Optional[bool] = None,
    parallelism: Optional[int] = None,
):
    cfg = get_config()
    ensure_lakekeeper_warehouse()
    ensure_risingwave_shared_source()

    use_background_ddl = cfg["rw_background_ddl"] if background_ddl is None else background_ddl
    eff_parallelism = parallelism
    if eff_parallelism is None and cfg["rw_streaming_parallelism"]:
        eff_parallelism = int(cfg["rw_streaming_parallelism"])

    session_prefix_stmts = []
    if eff_parallelism is not None:
        session_prefix_stmts.append(f"SET streaming_parallelism = {eff_parallelism};")
    sink_session_stmts = list(session_prefix_stmts)
    if use_background_ddl:
        sink_session_stmts.append("SET BACKGROUND_DDL = true;")
    table_session_prefix = "\n".join(session_prefix_stmts)
    sink_session_prefix = "\n".join(sink_session_stmts)

    print(f"[*] Introspecting PostgreSQL table '{schema}.{table_name}'...")
    meta = introspect_table(table_name, schema)
    
    pks_str = ", ".join(meta["primary_keys"])
    print(f"    Found {len(meta['columns'])} columns. Primary Key(s): [{pks_str}]")

    # 1. Ensure REPLICA IDENTITY FULL and Publication membership in PostgreSQL
    print(f"[*] Configuring PostgreSQL replication identity & publication for '{table_name}'...")
    pg_prep = f"""
    ALTER TABLE {schema}.{table_name} REPLICA IDENTITY FULL;
    DO $$
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'pg_cdc_publication') THEN
            CREATE PUBLICATION pg_cdc_publication;
        END IF;
    END $$;
    ALTER PUBLICATION pg_cdc_publication ADD TABLE {schema}.{table_name};
    """  # nosec B608 -- schema and table_name validated by validate_identifier()
    try:
        run_pg_query(pg_prep)
    except Exception as e:
        # Ignore if already in publication
        if "already in publication" not in str(e):
            print(f"    Note: {e}")

    # 2. Build RisingWave CDC Source Table DDL using shared source
    col_defs = [f"    {c['name']} {c['rw_type']}" for c in meta["columns"]]
    col_defs_str = ",\n".join(col_defs)
    rw_prefix = f"{schema}_" if schema != "public" else ""
    rw_source_table = f"{rw_prefix}{table_name}_source"
    rw_source_sql = f"""
    {table_session_prefix}
    CREATE TABLE IF NOT EXISTS {rw_source_table} (
{col_defs_str},
        PRIMARY KEY ({pks_str})
    ) FROM pg_cdc_source TABLE '{schema}.{table_name}';
    """
    print(f"[*] Registering RisingWave CDC source table '{rw_source_table}'...")
    run_rw_query(rw_source_sql)

    # 3. Build RisingWave Iceberg Sink DDL
    # Note: force_compaction = 'true' deduplicates multiple updates per key within a single
    # checkpoint barrier. snapshot = 'false' is intentionally omitted here because upsert sinks
    # from CDC retract streams require snapshot mode in RisingWave 3.x and initial Iceberg loads
    # need historical rows.
    rw_sink_name = f"{rw_prefix}{table_name}_iceberg_sink"
    iceberg_table_name = f"{rw_prefix}{table_name}_lakehouse"
    rw_sink_sql = f"""
    {sink_session_prefix}
    CREATE SINK IF NOT EXISTS {rw_sink_name}
    FROM {rw_source_table}
    WITH (
        connector = 'iceberg',
        type = 'upsert',
        primary_key = '{pks_str}',
        force_compaction = 'true',
        catalog.type = 'rest',
        catalog.uri = '{cfg['lakekeeper_uri']}',
        catalog.warehouse = '{cfg['lakekeeper_warehouse']}',
        database.name = 'lakehouse',
        table.name = '{iceberg_table_name}',
        s3.endpoint = '{cfg['s3_endpoint']}',
        s3.access.key = '{cfg['aws_access_key_id']}',
        s3.secret.key = '{cfg['aws_secret_access_key']}',
        s3.region = '{cfg['s3_region']}',
        s3.path.style.access = '{cfg['s3_path_style_access']}',
        create_table_if_not_exists = 'true'
    );
    """
    print(f"[*] Registering RisingWave Iceberg sink '{rw_sink_name}'...")
    run_rw_query(rw_sink_sql)

    print(f"✓ Table '{table_name}' successfully registered into CDC -> Iceberg pipeline!")

def get_target_schemas(schema: str) -> List[str]:
    if schema == "all":
        out = run_pg_query("""
            SELECT nspname FROM pg_namespace 
            WHERE nspname NOT LIKE 'pg_%' 
              AND nspname NOT IN ('information_schema', 'rw_catalog', 'lakekeeper')
            ORDER BY nspname;
        """)
        return [validate_identifier(s.strip(), "schema") for s in out.splitlines() if s.strip()]
    if "," in schema:
        return [validate_identifier(s.strip(), "schema") for s in schema.split(",") if s.strip()]
    return [validate_identifier(schema.strip(), "schema")]

def sync_all(
    schema: Optional[str] = None,
    background_ddl: Optional[bool] = None,
    parallelism: Optional[int] = None,
    allowlist_csv: Optional[str] = None,
    allowlist_file: Optional[str] = None,
    allow_all_schemas: bool = False,
):
    load_env_defaults()
    kubo_env = os.getenv("KUBO_ENV", "").strip().lower()

    if allow_all_schemas:
        if kubo_env != "local":
            print(
                f"ERROR: --allow-all-schemas is only permitted when KUBO_ENV=local (got '{kubo_env or '<unset>'}'). "
                "Provide an explicit non-PHI table allowlist via --allowlist, "
                "--allowlist-file, CDC_TABLE_ALLOWLIST, or CDC_ALLOWLIST_FILE.",
                file=sys.stderr,
            )
            sys.exit(2)
        target_spec = schema or "all"
        schemas = get_target_schemas(target_spec)
        for target_schema in schemas:
            _sync_discovered_schema(
                target_schema,
                background_ddl=background_ddl,
                parallelism=parallelism,
            )
        return

    resolved_csv = allowlist_csv if allowlist_csv is not None else os.getenv("CDC_TABLE_ALLOWLIST", "").strip()
    resolved_file = allowlist_file if allowlist_file is not None else os.getenv("CDC_ALLOWLIST_FILE", "").strip()

    try:
        entries = parse_allowlist(
            allowlist_csv=resolved_csv or None,
            allowlist_file=resolved_file or None,
        )
    except (ValueError, OSError) as exc:
        print(f"ERROR: Invalid CDC non-PHI allowlist: {exc}", file=sys.stderr)
        sys.exit(2)

    if not entries:
        print(
            "ERROR: Explicit non-PHI CDC table allowlist is required (blanket `--schema all` "
            "is disabled by default). Set CDC_TABLE_ALLOWLIST='schema.table,...', "
            "CDC_ALLOWLIST_FILE=config/cdc_allowlist.txt, or pass --allowlist. "
            "(For local dev only, pass --allow-all-schemas.)",
            file=sys.stderr,
        )
        sys.exit(2)

    print(f"[*] Synchronizing {len(entries)} allowlisted non-PHI table(s)...")
    for target_schema, table_name in entries:
        try:
            register_table(
                table_name,
                target_schema,
                background_ddl=background_ddl,
                parallelism=parallelism,
            )
        except Exception as e:
            print(f"⚠️  Skipping table '{target_schema}.{table_name}': {e}")


def _sync_discovered_schema(
    target_schema: str,
    background_ddl: Optional[bool] = None,
    parallelism: Optional[int] = None,
):
    validate_identifier(target_schema, "schema")
    print(f"[*] Discovering all candidate application tables in '{target_schema}' schema...")
    lakekeeper_exclude = ""
    if target_schema == "public":
        lakekeeper_exclude = """
          AND tablename NOT IN (
              'warehouse', 'warehouse_statistics', 'warehouse_statistics_history',
              'table', 'table_schema', 'table_current_schema', 'table_partition_spec',
              'table_default_partition_spec', 'table_sort_order', 'table_default_sort_order',
              'table_snapshot', 'table_snapshot_log', 'table_metadata_log', 'table_properties',
              'table_statistics', 'table_encryption_keys', 'table_refs', 'tabular',
              'partition_statistics', 'generic_table', 'generic_table_properties',
              'view', 'view_schema', 'view_version', 'view_version_log', 'view_properties',
              'view_representation', 'current_view_metadata_version',
              'namespace', 'project', 'role', 'role_assignment', 'role_assignment_sync',
              'role_membership', 'role_members_sync', 'secret', 'server', 'task',
              'task_config', 'task_log', 'users', 'idempotency_record', 'endpoint_statistics'
          )
        """
    list_sql = f"""
    SELECT tablename FROM pg_tables 
    WHERE schemaname = '{target_schema}' 
      AND tablename NOT LIKE 'pg_%' 
      AND tablename NOT LIKE 'sql_%'
      AND tablename NOT LIKE '_sqlx_%'
      {lakekeeper_exclude}
    ORDER BY tablename;
    """  # nosec B608 -- target_schema validated by validate_identifier()
    out = run_pg_query(list_sql)
    if not out:
        print(f"No user tables found in PostgreSQL schema '{target_schema}'.")
        return

    tables = [t.strip() for t in out.splitlines() if t.strip()]
    print(f"Found {len(tables)} tables in '{target_schema}': {', '.join(tables)}")

    for t in tables:
        try:
            register_table(t, target_schema, background_ddl=background_ddl, parallelism=parallelism)
        except Exception as e:
            print(f"⚠️  Skipping table '{target_schema}.{t}': {e}")

def list_tables(schema: str = "public"):
    schemas = get_target_schemas(schema)
    if len(schemas) > 1:
        for s in schemas:
            list_tables(s)
        return

    target_schema = schemas[0]
    print(f"\n=== Registered Pipelines Status (Schema: {target_schema}) ===")
    lakekeeper_exclude = ""
    if target_schema == "public":
        lakekeeper_exclude = """
          AND c.relname NOT IN (
              'warehouse', 'warehouse_statistics', 'warehouse_statistics_history',
              'table', 'table_schema', 'table_current_schema', 'table_partition_spec',
              'table_default_partition_spec', 'table_sort_order', 'table_default_sort_order',
              'table_snapshot', 'table_snapshot_log', 'table_metadata_log', 'table_properties',
              'table_statistics', 'table_encryption_keys', 'table_refs', 'tabular',
              'partition_statistics', 'generic_table', 'generic_table_properties',
              'view', 'view_schema', 'view_version', 'view_version_log', 'view_properties',
              'view_representation', 'current_view_metadata_version',
              'namespace', 'project', 'role', 'role_assignment', 'role_assignment_sync',
              'role_membership', 'role_members_sync', 'secret', 'server', 'task',
              'task_config', 'task_log', 'users', 'idempotency_record', 'endpoint_statistics'
          )
        """
    pg_tables_raw = run_pg_query(f"""
        SELECT c.relname,
               CASE WHEN pub.prrelid IS NOT NULL THEN 'YES' ELSE 'NO' END AS in_pub
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        LEFT JOIN (
            SELECT pr.prrelid 
            FROM pg_publication_rel pr
            JOIN pg_publication p ON p.oid = pr.prpubid
            WHERE p.pubname = 'pg_cdc_publication'
        ) pub ON pub.prrelid = c.oid
        WHERE n.nspname = '{target_schema}' AND c.relkind = 'r'
          AND c.relname NOT LIKE 'pg_%'
          AND c.relname NOT LIKE 'sql_%'
          AND c.relname NOT LIKE '_sqlx_%'
          {lakekeeper_exclude}
        ORDER BY c.relname;
    """)  # nosec B608 -- target_schema validated by validate_identifier()
    
    print(f"{'Table Name':<28} | {'In Publication':<15} | {'RW Source Table':<28} | {'RW Iceberg Sink':<28}")
    print("-" * 105)
    for line in pg_tables_raw.splitlines():
        if not line.strip():
            continue
        tbl, in_pub = line.split("|")
        rw_prefix = f"{target_schema}_" if target_schema != "public" else ""
        src_name = f"{rw_prefix}{tbl}_source"
        sink_name = f"{rw_prefix}{tbl}_iceberg_sink"
        qualified_name = f"{target_schema}.{tbl}"
        print(f"{qualified_name:<28} | {in_pub:<15} | {src_name:<28} | {sink_name:<28}")

def drop_table(table_name: str, schema: str = "public"):
    validate_identifier(schema, "schema")
    validate_identifier(table_name, "table")
    print(f"[*] Deregistering table '{schema}.{table_name}' from pipeline...")
    rw_prefix = f"{schema}_" if schema != "public" else ""
    rw_sink_name = f"{rw_prefix}{table_name}_iceberg_sink"
    rw_source_table = f"{rw_prefix}{table_name}_source"

    try:
        run_rw_query(f"DROP SINK IF EXISTS {rw_sink_name};")
        print(f"✓ Dropped sink '{rw_sink_name}'")
    except Exception as e:
        print(f"Note: {e}")

    try:
        run_rw_query(f"DROP TABLE IF EXISTS {rw_source_table};")
        print(f"✓ Dropped source table '{rw_source_table}'")
    except Exception as e:
        print(f"Note: {e}")

    try:
        run_pg_query(f"ALTER PUBLICATION pg_cdc_publication DROP TABLE IF EXISTS {schema}.{table_name};")
        print(f"✓ Removed '{table_name}' from pg_cdc_publication")
    except Exception as e:
        print(f"Note: {e}")

def compact_table(table_name: Optional[str] = None):
    def _run_vacuum(sink: str):
        print(f"[*] Running maintenance/compaction on '{sink}'...")
        try:
            run_rw_query(f"VACUUM FULL {sink};")
            print(f"✓ Full compaction completed for '{sink}'.")
        except Exception as e:
            if "compactor" in str(e).lower() or "no iceberg compactor" in str(e).lower():
                try:
                    run_rw_query(f"VACUUM {sink};")
                    print(f"✓ Manifest rewrite & snapshot expiration completed for '{sink}'.")
                except Exception as inner_e:
                    print(f"Error maintaining '{sink}': {inner_e}")
            else:
                print(f"Error maintaining '{sink}': {e}")

    if table_name:
        validate_identifier(table_name, "table")
        sink_name = f"{table_name}_iceberg_sink"
        _run_vacuum(sink_name)
    else:
        sinks_raw = run_rw_query("SELECT name FROM rw_catalog.rw_sinks;")
        iceberg_sinks = [s.strip() for s in sinks_raw.splitlines() if "_iceberg_sink" in s]
        if not iceberg_sinks:
            print("No active Iceberg sinks found to compact.")
            return
        for s in iceberg_sinks:
            _run_vacuum(s)

def main():
    parser = argparse.ArgumentParser(description="Generic Pipeline Manager for PostgreSQL CDC -> RisingWave -> Iceberg")
    subparsers = parser.add_subparsers(dest="command", required=True)

    # register-table
    reg_parser = subparsers.add_parser("register-table", help="Register an arbitrary table into the CDC pipeline")
    reg_parser.add_argument("--table", required=True, help="Name of the table")
    reg_parser.add_argument("--schema", default="public", help="PostgreSQL schema name (default: public)")
    reg_parser.add_argument("--no-background-ddl", action="store_true", help="Wait synchronously for sink backfill instead of using BACKGROUND_DDL")
    reg_parser.add_argument("--parallelism", type=int, default=None, help="Explicit RisingWave streaming_parallelism for created jobs")

    # sync-all
    sync_parser = subparsers.add_parser("sync-all", help="Register allowlisted non-PHI tables (or local dev discovery)")
    sync_parser.add_argument("--schema", default=None, help="PostgreSQL schema name (only with --allow-all-schemas)")
    sync_parser.add_argument("--allowlist", default=None, help="Comma-separated non-PHI schema.table allowlist")
    sync_parser.add_argument("--allowlist-file", default=None, help="Path to newline-separated non-PHI allowlist file")
    sync_parser.add_argument("--allow-all-schemas", action="store_true", help="Local dev only: enable schema-wide auto-discovery")
    sync_parser.add_argument("--no-background-ddl", action="store_true", help="Wait synchronously for sink backfill instead of using BACKGROUND_DDL")
    sync_parser.add_argument("--parallelism", type=int, default=None, help="Explicit RisingWave streaming_parallelism for created jobs")

    # list-tables
    list_parser = subparsers.add_parser("list-tables", help="List registered pipeline tables and their status")
    list_parser.add_argument("--schema", default="public", help="PostgreSQL schema name (default: public)")

    # drop-table
    drop_parser = subparsers.add_parser("drop-table", help="Deregister table from RisingWave CDC & Iceberg sinks")
    drop_parser.add_argument("--table", required=True, help="Name of the table")
    drop_parser.add_argument("--schema", default="public", help="PostgreSQL schema name")

    # compact-table
    comp_parser = subparsers.add_parser("compact-table", help="Trigger Iceberg compaction")
    comp_parser.add_argument("--table", default=None, help="Specific table name (or compact all if omitted)")

    # ensure-warehouse
    subparsers.add_parser("ensure-warehouse", help="Bootstrap Lakekeeper and create/reconcile the warehouse")

    args = parser.parse_args()

    try:
        if args.command == "ensure-warehouse":
            ensure_warehouse_cli()
        elif args.command == "register-table":
            load_env_defaults()
            validate_identifier(args.schema, "schema")
            validate_identifier(args.table, "table")
            kubo_env = os.getenv("KUBO_ENV", "").strip().lower()
            if kubo_env != "local":
                allowed = parse_allowlist(
                    allowlist_csv=os.getenv("CDC_TABLE_ALLOWLIST", "").strip() or None,
                    allowlist_file=os.getenv("CDC_ALLOWLIST_FILE", "").strip() or None,
                )
                if (args.schema, args.table) not in allowed:
                    print(
                        f"ERROR: Table '{args.schema}.{args.table}' is not in the non-PHI CDC allowlist "
                        f"(KUBO_ENV='{kubo_env or '<unset>'}'). Add it to CDC_TABLE_ALLOWLIST or CDC_ALLOWLIST_FILE.",
                        file=sys.stderr,
                    )
                    sys.exit(2)
            bg = False if args.no_background_ddl else None
            register_table(args.table, args.schema, background_ddl=bg, parallelism=args.parallelism)
        elif args.command == "sync-all":
            bg = False if args.no_background_ddl else None
            sync_all(
                schema=args.schema,
                background_ddl=bg,
                parallelism=args.parallelism,
                allowlist_csv=args.allowlist,
                allowlist_file=args.allowlist_file,
                allow_all_schemas=args.allow_all_schemas,
            )
        elif args.command == "list-tables":
            list_tables(args.schema)
        elif args.command == "drop-table":
            drop_table(args.table, args.schema)
        elif args.command == "compact-table":
            compact_table(args.table)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(2)

if __name__ == "__main__":
    main()
