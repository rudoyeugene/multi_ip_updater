FROM alpine:3.25
RUN apk add --no-cache coreutils bash curl jq ca-certificates
COPY entrypoint.sh /
RUN chmod +x /entrypoint.sh
ENTRYPOINT ["/bin/bash", "/entrypoint.sh"]