# Build the manager binary
FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine3.25@sha256:116c17d8c68fa18fe4d06e6701246279c4640780f2b45d91282fa33b3bc8e3b1 AS builder
ARG BUILDPLATFORM
ARG TARGETOS
ARG TARGETARCH

WORKDIR /workspace
# Copy the Go Modules manifests
COPY api/ api/
COPY go.mod go.mod
COPY go.sum go.sum

# Copy the go source
COPY main.go main.go
#COPY api/ api/
COPY controllers/ controllers/
COPY manager/ manager/

# Build
RUN CGO_ENABLED=0 GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GO111MODULE=on \
    go build -a -o converter main.go

# Use alpine as minimal base image to package the converter binary
FROM alpine:3.25.0@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc

# renovate: datasource=repology depName=alpine_3_25/busybox versioning=apk syncWith=alpine
ARG BUSYBOX_VERSION=1.37.0-r32
# renovate: datasource=repology depName=alpine_3_25/libretls versioning=apk syncWith=alpine
ARG LIBRETLS_VERSION=3.8.1-r0
# renovate: datasource=repology depName=alpine_3_25/openssl versioning=apk syncWith=alpine
ARG OPENSSL_VERSION=3.5.10-r0
# renovate: datasource=repology depName=alpine_3_25/zlib versioning=apk syncWith=alpine
ARG ZLIB_VERSION=1.4-r0

RUN apk add --no-cache --upgrade \
        busybox="${BUSYBOX_VERSION}" \
        libretls="${LIBRETLS_VERSION}" \
        openssl="${OPENSSL_VERSION}" \
        zlib="${ZLIB_VERSION}"

ENV USER_UID=2001 \
    USER_NAME=converter \
    GROUP_NAME=converter

WORKDIR /
COPY --from=builder --chown=${USER_UID} /workspace/converter .

RUN addgroup ${GROUP_NAME} && adduser -D -G ${GROUP_NAME} -u ${USER_UID} ${USER_NAME}
USER ${USER_UID}

ENTRYPOINT ["/converter"]
