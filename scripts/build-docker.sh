#!/bin/sh
# Build the Compose image without starting or replacing the running service.
set -eu
cd "$(dirname "$0")/.."
docker compose -f deploy/compose.build.yaml build --no-cache push
