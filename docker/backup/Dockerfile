FROM golang:1.26-alpine AS age-builder
ARG AGE_VERSION=v1.3.1
RUN CGO_ENABLED=0 go install "filippo.io/age/cmd/age@${AGE_VERSION}"

FROM alpine:3.21

RUN apk upgrade --no-cache \
    && apk add --no-cache \
        aws-cli \
        bash \
        coreutils \
        gnupg \
        postgresql16-client \
    && adduser -D -u 10001 -h /home/backupuser backupuser \
    && mkdir -p /tmp/backup-work \
    && chown -R 10001:10001 /tmp/backup-work /home/backupuser

COPY --from=age-builder /go/bin/age /usr/local/bin/age

WORKDIR /home/backupuser
USER 10001

ENTRYPOINT ["/scripts/backup_postgres.sh"]
