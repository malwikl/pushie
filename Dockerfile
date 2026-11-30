FROM golang:1.27.4-alpine AS builder
RUN apk upgrade --no-cache libcrypto3 libssl3 zlib
WORKDIR /src
COPY src/go.mod src/go.sum ./
RUN go mod download
COPY src/ ./
COPY scripts/collect-go-licenses.sh /usr/local/bin/
RUN CGO_ENABLED=0 sh /usr/local/bin/collect-go-licenses.sh /licenses .
RUN build_version=$(go run ./cmd/buildversion) && CGO_ENABLED=0 go build -mod=readonly -trimpath -ldflags="-s -w -X main.buildVersion=$build_version" -o /pushie .
FROM alpine:3.24 AS runtime
RUN apk upgrade --no-cache libcrypto3 libssl3 zlib \
    && apk add --no-cache ca-certificates && addgroup -S app && adduser -S -G app app && mkdir -p /data && chown -R app:app /data
FROM alpine:3.24 AS alpine-sources
RUN apk add --no-cache abuild git
COPY --from=runtime /lib/apk/db/installed /tmp/runtime-packages
COPY scripts/collect-alpine-sources.sh /usr/local/bin/
RUN sh /usr/local/bin/collect-alpine-sources.sh /tmp/runtime-packages /alpine-sources

FROM runtime
COPY LICENSE THIRD_PARTY_NOTICES.md /usr/share/doc/pushie/
COPY --from=builder /licenses/ /usr/share/doc/pushie/licenses/
COPY --from=alpine-sources /alpine-sources/ /usr/share/doc/pushie/alpine-sources/
COPY --from=builder /pushie /usr/local/bin/pushie
USER app
EXPOSE 8099
ENV ADDR=:8099 DB_PATH=/data/webpush.sqlite
CMD ["/usr/local/bin/pushie"]
