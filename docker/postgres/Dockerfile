# PostgreSQL 16 with Apache AGE + pg_trgm + fuzzystrmatch
# Copies Apache AGE 1.5.0 extension artifacts onto a freshly patched postgres:16-bookworm base
# and rebuilds gosu with Go 1.27 to eliminate upstream Debian 12.5 OS and Go stdlib CVEs.
FROM apache/age:release_PG16_1.5.0 AS age-src

FROM golang:1.27-bookworm AS gosu-builder
ARG GOSU_VERSION=1.20
RUN git clone --depth 1 --branch "${GOSU_VERSION}" https://github.com/tianon/gosu.git /src/gosu \
    && cd /src/gosu \
    && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /usr/local/bin/gosu .

FROM postgres:16-bookworm

RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/*

COPY --from=gosu-builder --chmod=0755 /usr/local/bin/gosu /usr/local/bin/gosu
COPY --from=age-src /usr/lib/postgresql/16/lib/age.so /usr/lib/postgresql/16/lib/age.so
COPY --from=age-src /usr/share/postgresql/16/extension/age* /usr/share/postgresql/16/extension/
