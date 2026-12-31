FROM golang:1.27-bookworm AS supercronic-builder
ARG SUPERCRONIC_VERSION=v0.2.52
RUN git clone --depth 1 --branch "${SUPERCRONIC_VERSION}" https://github.com/aptible/supercronic.git /src/supercronic \
    && cd /src/supercronic \
    && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /usr/local/bin/supercronic .

FROM python:3.12-slim-bookworm

# Install psql client, curl, bash, ca-certificates, and tzdata (no root cron daemon)
RUN apt-get update && apt-get upgrade -y --no-install-recommends && apt-get install -y --no-install-recommends \
    bash \
    ca-certificates \
    curl \
    postgresql-client \
    tzdata \
    && rm -rf /var/lib/apt/lists/*

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Copy supercronic rebuilt with patched Go 1.27 stdlib for non-root scheduled compaction
COPY --from=supercronic-builder --chmod=0755 /usr/local/bin/supercronic /usr/local/bin/supercronic

# Install exact pinned Python dependencies
COPY docker/compactor/requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir -r /tmp/requirements.txt && rm -f /tmp/requirements.txt

# Create non-root user (UID 10001) and app directory
RUN useradd --create-home --uid 10001 --shell /bin/bash compactor \
    && mkdir -p /app \
    && chown -R compactor:compactor /app /home/compactor

WORKDIR /app

# Entrypoint safely persists shell-escaped Docker env vars (mode 0600) for supercronic
COPY --chmod=0755 docker/compactor/entrypoint.sh /entrypoint.sh

USER compactor

# Pre-install DuckDB extensions in the non-root user's home directory
RUN python3 -c "import duckdb; c = duckdb.connect(); c.execute('INSTALL httpfs; INSTALL iceberg;')"

ENTRYPOINT ["/entrypoint.sh"]
