FROM alpine:3.20

# Install lightweight dependencies (psql client, bash, curl)
RUN apk add --no-cache \
    bash \
    postgresql16-client \
    curl \
    tzdata

WORKDIR /app

# Copy default crontab
COPY docker/compactor/crontab /etc/crontabs/root
RUN chmod 0600 /etc/crontabs/root

# Setup entrypoint script that supports overriding cron schedule via $COMPACT_CRON
RUN echo '#!/usr/bin/env bash' > /entrypoint.sh && \
    echo 'set -e' >> /entrypoint.sh && \
    echo 'if [ -n "$COMPACT_CRON" ]; then' >> /entrypoint.sh && \
    echo '  echo "$COMPACT_CRON /scripts/run_compaction.sh >> /var/log/compactor.log 2>&1" > /etc/crontabs/root' >> /entrypoint.sh && \
    echo 'fi' >> /entrypoint.sh && \
    echo 'chmod 0600 /etc/crontabs/root' >> /entrypoint.sh && \
    echo 'touch /var/log/compactor.log' >> /entrypoint.sh && \
    echo 'echo "Starting RisingWave Iceberg Compactor Daemon..."' >> /entrypoint.sh && \
    echo 'crond -b -l 8' >> /entrypoint.sh && \
    echo 'exec tail -f /var/log/compactor.log' >> /entrypoint.sh && \
    chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
