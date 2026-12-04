#!/usr/bin/env bash
set -euo pipefail

docker run --rm --workdir /repo \
    --mount "type=bind,source=$PWD/Dockerfile,target=/repo/Dockerfile,readonly" \
    --mount "type=bind,source=$PWD/.trivyignore.yaml,target=/repo/.trivyignore.yaml,readonly" \
    ghcr.io/aquasecurity/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36 \
    config --ignorefile .trivyignore.yaml --severity HIGH,CRITICAL --exit-code 1 Dockerfile
