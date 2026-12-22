FROM alpine:3.20.6

RUN apk add --no-cache curl aws-cli bash \
    && adduser -D -u 10001 appuser

COPY docker/minio-init/init.sh /init.sh
RUN chmod 0755 /init.sh

USER 10001

ENTRYPOINT ["/init.sh"]
