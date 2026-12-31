# PostgreSQL 16 with Apache AGE + pg_trgm + fuzzystrmatch
# Copies Apache AGE 1.5.0 extension artifacts onto a freshly patched postgres:16-bookworm base
# to eliminate stale Debian 12.5 OS and gosu CVEs from upstream apache/age:release_PG16_1.5.0.
FROM apache/age:release_PG16_1.5.0 AS age-src

FROM postgres:16-bookworm

RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/*

COPY --from=age-src /usr/lib/postgresql/16/lib/age.so /usr/lib/postgresql/16/lib/age.so
COPY --from=age-src /usr/share/postgresql/16/extension/age* /usr/share/postgresql/16/extension/
