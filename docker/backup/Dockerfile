FROM alpine:3.21

RUN apk upgrade --no-cache \
    && apk add --no-cache \
        age \
        aws-cli \
        bash \
        coreutils \
        gnupg \
        postgresql16-client \
    && adduser -D -u 10001 -h /home/backupuser backupuser \
    && mkdir -p /tmp/backup-work \
    && chown -R 10001:10001 /tmp/backup-work /home/backupuser

WORKDIR /home/backupuser
USER 10001

ENTRYPOINT ["/scripts/backup_postgres.sh"]
