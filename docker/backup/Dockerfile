FROM golang:1.26-alpine AS age-builder
ARG AGE_VERSION=v1.3.1
ARG X_CRYPTO_VERSION=v0.55.0
RUN apk add --no-cache git \
    && git clone --depth 1 --branch "${AGE_VERSION}" https://github.com/FiloSottile/age.git /src/age
WORKDIR /src/age
RUN go get "golang.org/x/crypto@${X_CRYPTO_VERSION}" \
    && go mod tidy \
    && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /usr/local/bin/age ./cmd/age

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

COPY --from=age-builder /usr/local/bin/age /usr/local/bin/age

WORKDIR /home/backupuser
USER 10001

ENTRYPOINT ["/scripts/backup_postgres.sh"]
