FROM python:3.12-slim-bookworm

ARG TARGETARCH=amd64
ARG SUPERCRONIC_VERSION=v0.2.33

# Install psql client, curl, bash, ca-certificates, and tzdata (no root cron daemon)
RUN apt-get update && apt-get upgrade -y --no-install-recommends && apt-get install -y --no-install-recommends \
    bash \
    ca-certificates \
    curl \
    postgresql-client \
    tzdata \
    && rm -rf /var/lib/apt/lists/*

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Install pinned supercronic with SHA-256 verification for non-root scheduled compaction
RUN set -euo pipefail; \
    case "${TARGETARCH}" in \
        amd64) \
            SC_URL="https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-amd64"; \
            SC_SHA="feefa310da569c81b99e1027b86b27b51e6ee9ab647747b49099645120cfc671" \
            ;; \
        arm64) \
            SC_URL="https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-arm64"; \
            SC_SHA="f1f8585c66de020fef494dd636058f99949d108f569fef00016a1c8b9eb145b3" \
            ;; \
        *) echo "Unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "${SC_URL}" -o /usr/local/bin/supercronic; \
    echo "${SC_SHA}  /usr/local/bin/supercronic" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/supercronic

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
