#!/usr/bin/env bash
set -euo pipefail

layout=${1:?Usage: check-image-attestations.sh OCI_LAYOUT}
index=$(jq -er '.manifests | if length == 1 then .[0].digest else error("Expected one release index") end' \
    "$layout/index.json")

for arch in amd64 arm64; do
    image=$(jq -er --arg arch "$arch" \
        '.manifests[] | select(.platform.os == "linux" and .platform.architecture == $arch) | .digest' \
        "$layout/blobs/sha256/${index#sha256:}")
    attestation=$(jq -er --arg digest "$image" \
        '.manifests[] | select(.annotations["vnd.docker.reference.digest"] == $digest and
            .annotations["vnd.docker.reference.type"] == "attestation-manifest") | .digest' \
        "$layout/blobs/sha256/${index#sha256:}")
    jq -e '[.layers[].annotations["in-toto.io/predicate-type"]] |
        any(.[]; contains("spdx")) and any(.[]; contains("slsa"))' \
        "$layout/blobs/sha256/${attestation#sha256:}"
done
