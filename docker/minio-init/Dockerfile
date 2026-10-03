FROM alpine:3.20

RUN apk add --no-cache curl aws-cli bash

COPY docker/minio-init/init.sh /init.sh
RUN chmod +x /init.sh

ENTRYPOINT ["/init.sh"]
