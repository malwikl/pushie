# syntax=docker/dockerfile:1
FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine@sha256:116c17d8c68fa18fe4d06e6701246279c4640780f2b45d91282fa33b3bc8e3b1 AS builder
RUN apk upgrade --no-cache
WORKDIR /src
COPY src/go.mod src/go.sum ./
RUN go mod download
COPY src/ ./
COPY scripts/collect-go-licenses.sh /usr/local/bin/
ARG TARGETOS
ARG TARGETARCH
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH \
    sh /usr/local/bin/collect-go-licenses.sh /licenses .
ARG PUSHIE_RELEASE=dev
RUN build_version=$(go run ./cmd/buildversion) && CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -mod=readonly -trimpath -tags timetzdata -ldflags="-s -w -X main.buildVersion=$build_version -X main.releaseVersion=$PUSHIE_RELEASE" -o /pushie .
FROM ghcr.io/linuxserver/baseimage-alpine:3.24@sha256:9422d2bfe642ec27ee974bf58add50e4b3b9b5d15eeb41af0844e3cbc3e8f3e3 AS runtime
RUN apk upgrade --no-cache \
    && mkdir -p /data

FROM alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS alpine-sources
RUN apk upgrade --no-cache \
    && apk add --no-cache abuild git
COPY --from=runtime /lib/apk/db/installed /tmp/runtime-packages
COPY scripts/collect-alpine-sources.sh /usr/local/bin/
COPY scripts/alpine-distfiles/ /usr/local/share/alpine-distfiles/
RUN sh /usr/local/bin/collect-alpine-sources.sh /tmp/runtime-packages /alpine-sources

FROM runtime
COPY LICENSE THIRD_PARTY_NOTICES.md /usr/share/doc/pushie/
COPY --from=builder /licenses/ /usr/share/doc/pushie/licenses/
COPY --from=alpine-sources /alpine-sources/ /usr/share/doc/pushie/alpine-sources/
COPY --from=builder --chown=0:0 --chmod=0555 /pushie /usr/local/bin/pushie
EXPOSE 8099
ENV ADDR=:8099
COPY --chown=0:0 root/ /
ENV PUID=1000 PGID=1000 UMASK=027 TZ=UTC CHOWN_MODE=auto \
    APP_DATA_DIR=/data APP_CONFIG_DIR=/config S6_BEHAVIOUR_IF_STAGE2_FAILS=2 \
    S6_SERVICES_GRACETIME=20000
