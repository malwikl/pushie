#!/usr/bin/env bash
set -euo pipefail

compose=(docker compose -f compose.distroless.yml)
if [[ -e .env || -e shared-data ]]; then
  echo 'Use a fresh checkout with no .env or shared-data.' >&2
  exit 1
fi
cleanup() {
  local status=$?
  if ((status != 0)); then "${compose[@]}" logs --no-color push >&2 || true; fi
  "${compose[@]}" down --timeout 15 >/dev/null 2>&1 || true
  rm -f .env
  sudo rm -rf shared-data
}
trap cleanup EXIT
mkdir shared-data
sudo chown 1000:1000 shared-data
sudo chmod 0750 shared-data
export PUID=1000 PGID=1000
touch .env
"${compose[@]}" build --pull
image=pushie:distroless-local
[[ $(docker image inspect -f '{{.Config.User}}' "$image") == 1000:1000 ]]
{
  docker run --rm "$image" genkeys
  printf 'SEND_TOKEN=%s\nADMIN_TOKEN=%s\n' "$(openssl rand -hex 32)" "$(openssl rand -hex 32)"
  printf 'ORIGIN=http://localhost:8099\nVAPID_SUBJECT=mailto:test@example.com\n'
} > .env
"${compose[@]}" up --no-build --wait --wait-timeout 60
"${compose[@]}" exec -T push /usr/local/bin/healthcheck http://127.0.0.1:8099/healthz
sudo test -s shared-data/webpush.sqlite
[[ $(sudo stat -c '%u:%g:%a' shared-data/webpush.sqlite) == 1000:1000:600 ]]
inode=$(sudo stat -c '%i' shared-data/webpush.sqlite)
"${compose[@]}" down
"${compose[@]}" up --no-build --wait --wait-timeout 60
[[ $(sudo stat -c '%i' shared-data/webpush.sqlite) == "$inode" ]]
if docker run --rm --entrypoint /bin/sh "$image" -c true; then
  echo 'Unexpected shell in runtime image' >&2
  exit 1
fi
