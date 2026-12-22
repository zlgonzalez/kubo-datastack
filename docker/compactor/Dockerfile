FROM python:3.12.9-slim-bookworm

ARG TARGETARCH=amd64
ARG SUPERCRONIC_VERSION=v0.2.33

# Install psql client, curl, bash, ca-certificates, and tzdata (no root cron daemon)
RUN apt-get update && apt-get install -y --no-install-recommends \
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
            SC_SHA="fe9525224be5a4d2c7a49711e33159b321662988d68122f593261b120c7f571d" \
            ;; \
        arm64) \
            SC_URL="https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-arm64"; \
            SC_SHA="c2f0c3c4427b963d7f46166a5e1b86d60c534789c2e867c5c8133d137d106684" \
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
