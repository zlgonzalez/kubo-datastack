#!/usr/bin/env python3
"""
kubo-datastack/examples/lancedb/seed_sample.py
Domain-agnostic multi-batch seed & hybrid-search verification helper for test_lancedb.sh.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import lancedb

ROOT_DIR = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT_DIR / "scripts"))

from compact_lancedb import resolve_lancedb_connection_params  # noqa: E402

SAMPLE_BATCHES = [
    [
        {
            "id": "doc-001",
            "title": "PostgreSQL Logical Replication",
            "category": "database",
            "text": "Logical replication streams row-level mutations from PostgreSQL WAL.",
            "vector": [0.9, 0.1, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        },
        {
            "id": "doc-002",
            "title": "Apache Iceberg Snapshots",
            "category": "lakehouse",
            "text": "Apache Iceberg manages immutable Parquet data files and atomic snapshots.",
            "vector": [0.1, 0.9, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        },
    ],
    [
        {
            "id": "doc-003",
            "title": "LanceDB Hybrid Search",
            "category": "vector",
            "text": "LanceDB combines vector similarity search with BM25 full-text retrieval.",
            "vector": [0.0, 0.1, 0.9, 0.0, 0.0, 0.0, 0.0, 0.0],
        },
    ],
    [
        {
            "id": "doc-004",
            "title": "Streaming Materialized Views",
            "category": "streaming",
            "text": "RisingWave incrementally updates materialized views over event streams.",
            "vector": [0.0, 0.0, 0.1, 0.9, 0.0, 0.0, 0.0, 0.0],
        },
    ],
]


def seed_table(table_name: str) -> None:
    params = resolve_lancedb_connection_params()
    db = lancedb.connect(params["uri"], storage_options=params["storage_options"])
    tbl = db.open_table(table_name)
    for batch in SAMPLE_BATCHES:
        tbl.add(batch)
    print(f"✓ Seeded {tbl.count_rows()} rows across {len(SAMPLE_BATCHES)} batches into '{table_name}'.")


def verify_search(table_name: str) -> None:
    params = resolve_lancedb_connection_params()
    db = lancedb.connect(params["uri"], storage_options=params["storage_options"])
    tbl = db.open_table(table_name)

    vec_hits = tbl.search([0.0, 0.1, 0.9, 0.0, 0.0, 0.0, 0.0, 0.0]).limit(2).to_list()
    if not vec_hits or vec_hits[0]["id"] != "doc-003":
        raise RuntimeError(f"Unexpected vector search result: {vec_hits}")

    fts_hits = tbl.search("BM25 full-text", query_type="fts").limit(2).to_list()
    if not fts_hits or fts_hits[0]["id"] != "doc-003":
        raise RuntimeError(f"Unexpected FTS search result: {fts_hits}")

    hybrid_hits = (
        tbl.search(query_type="hybrid")
        .vector([0.0, 0.1, 0.9, 0.0, 0.0, 0.0, 0.0, 0.0])
        .text("BM25 full-text")
        .limit(2)
        .to_list()
    )
    if not hybrid_hits or hybrid_hits[0]["id"] != "doc-003":
        raise RuntimeError(f"Unexpected hybrid search result: {hybrid_hits}")

    print(f"✓ Verified vector, FTS, and hybrid search on '{table_name}' (top match: {hybrid_hits[0]['id']}).")


def main() -> int:
    parser = argparse.ArgumentParser(description="Seed and verify domain-agnostic LanceDB sample table")
    parser.add_argument("action", choices=["seed", "verify"])
    parser.add_argument("--table", default="sample_documents")
    args = parser.parse_args()

    if args.action == "seed":
        seed_table(args.table)
    else:
        verify_search(args.table)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
