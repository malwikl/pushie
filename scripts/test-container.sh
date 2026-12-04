#!/usr/bin/env bash
set -euo pipefail

image=${1:?Usage: test-container.sh IMAGE pushie|cookindex}
app=${2:?Specify pushie or cookindex}
platform_args=()
if [[ -n ${TEST_PLATFORM:-} ]]; then platform_args=(--platform "$TEST_PLATFORM"); fi

prefix="container-init-$app-$$-$RANDOM"
container="$prefix"
tmp=$(mktemp -d)
volumes=()
bind=
cleanup() {
  local status=$?
  if ((status != 0)); then docker logs "$container" >&2 2>/dev/null || true; fi
  docker rm -f "$container" >/dev/null 2>&1 || true
  if (("${#volumes[@]}")); then docker volume rm "${volumes[@]}" >/dev/null 2>&1 || true; fi
  if ! rm -rf "$tmp" 2>/dev/null; then
    # The bind fixture can contain files owned by an arbitrary container UID.
    run --rm --entrypoint /bin/sh --mount "$bind" "$image" \
      -ec 'find /data -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +' >/dev/null
    rm -rf "$tmp"
  fi
}
trap cleanup EXIT

run() { docker run "${platform_args[@]}" "$@"; }
volume() {
  volumes+=("$prefix-$1")
  docker volume create "$prefix-$1" >/dev/null
}
fixture() {
  local data=$1 script=$2
  shift 2
  run --rm --entrypoint /bin/sh --mount "$data" "$@" "$image" -ec "$script"
}

env_args=()
case "$app" in
  pushie)
    port=8099
    db=webpush.sqlite
    file_mode=600
    legacy_uid=100
    legacy_gid=101
    keys=$(run --rm --user 1000:1000 --entrypoint /usr/local/bin/pushie "$image" genkeys)
    export VAPID_PUBLIC_KEY VAPID_PRIVATE_KEY SEND_TOKEN ADMIN_TOKEN
    VAPID_PUBLIC_KEY=$(sed -n 's/^VAPID_PUBLIC_KEY=//p' <<< "$keys")
    VAPID_PRIVATE_KEY=$(sed -n 's/^VAPID_PRIVATE_KEY=//p' <<< "$keys")
    SEND_TOKEN=$(openssl rand -hex 32)
    ADMIN_TOKEN=$(openssl rand -hex 32)
    env_args=(-e VAPID_PUBLIC_KEY -e VAPID_PRIVATE_KEY -e SEND_TOKEN -e ADMIN_TOKEN
      -e ORIGIN=http://localhost:8099 -e VAPID_SUBJECT=mailto:test@example.com)
    ;;
  cookindex) port=8080; db=recipes.db; file_mode=640; legacy_uid=10001; legacy_gid=10001 ;;
  *) echo "Unknown app $app" >&2; exit 1 ;;
esac

start() {
  run --detach --name "$container" --publish "127.0.0.1::$port" \
    --security-opt no-new-privileges:true "${env_args[@]}" "$@" "$image" >/dev/null
  healthy
}

healthy() {
  local address
  for ((attempt=0; attempt<45; attempt++)); do
    if address=$(docker port "$container" "$port/tcp" 2>/dev/null) &&
      curl --fail --silent --max-time 2 "http://$address/healthz" >/dev/null; then
      return
    fi
    if [[ $(docker inspect --format '{{.State.Running}}' "$container") != true ]]; then break; fi
    sleep 1
  done
  docker logs "$container" >&2
  return 1
}

inspect_identity() {
  local uid=$1 gid=$2 mask=$3 pid
  pid=$(docker exec "$container" s6-svstat -o pid "/run/service/svc-$app")
  docker exec --user "$uid:$gid" "$container" /bin/sh -ec '
    status=/proc/$5/status
    test "$5" -gt 1
    tr "\000" "\n" <"/proc/$5/cmdline" | grep -Fxq "/usr/local/bin/$4"
    awk -v uid="$1" -v gid="$2" -v mask="$3" "
      /^Uid:/ { if (\$2 != uid || \$3 != uid || \$4 != uid || \$5 != uid) bad=1 }
      /^Gid:/ { if (\$2 != gid || \$3 != gid || \$4 != gid || \$5 != gid) bad=1 }
      /^Groups:/ { for (i=2; i<=NF; i++) if (\$i == 0) bad=1 }
      /^Umask:/ { if (\$2 != mask) bad=1 }
      /^Cap(Inh|Prm|Eff|Amb):/ { if (\$2 !~ /^0+$/) bad=1; caps++ }
      /^NoNewPrivs:/ { if (\$2 == 1) nnp=1 }
      END { exit (bad || caps != 4 || !nnp) }
    " "$status" || { cat "$status" >&2; exit 1; }
    path="/usr/local/bin/$4"
    test "$(stat -c "%u:%g:%a" "$path")" = 0:0:555
    test ! -w "$path"
    for path in /etc/s6-overlay /etc/s6-overlay/s6-rc.d \
      /etc/s6-overlay/s6-rc.d/svc-"$4"/run /etc/s6-overlay/s6-rc.d/svc-"$4"/finish; do
      test ! -w "$path"
    done
    awk "/^Uid:/ {exit (\$2 != 0)}" /proc/1/status
  ' sh "$uid" "$gid" "$mask" "$app" "$pid"
}

stop() {
  docker stop --time 20 "$container" >/dev/null
  [[ $(docker inspect --format '{{.State.ExitCode}}' "$container") == 0 ]]
}

remove() { docker rm "$container" >/dev/null; }

fail() {
  local expected=$1 output
  shift
  run --detach --name "$container" --security-opt no-new-privileges:true \
    "${env_args[@]}" "$@" "$image" >/dev/null
  for ((attempt=0; attempt<30; attempt++)); do
    if [[ $(docker inspect --format '{{.State.Running}}' "$container") == false ]]; then break; fi
    sleep 1
  done
  output=$(docker logs "$container" 2>&1)
  [[ $(docker inspect --format '{{.State.Running}}:{{.State.ExitCode}}' "$container") != false:0 ]]
  if [[ $(docker inspect --format '{{.State.Running}}' "$container") != false ]] ||
    ! grep -Fq "$expected" <<< "$output" ||
    grep -Eq 'server\.started|Listening on http' <<< "$output"; then
    echo "Expected startup failure with $expected, got $output" >&2
    return 1
  fi
  remove
}

echo 'Default process identity, permissions, named volume, SQLite restart and SIGTERM'
volume default
data="type=volume,source=$prefix-default,target=/data"
start --mount "$data"
inspect_identity 1000 1000 0027
docker exec "$container" s6-setuidgid abc /bin/busybox wget -q -O /dev/null "http://127.0.0.1:$port/healthz"
stop
fixture "$data" "
  test \"\$(stat -c '%u:%g:%a' /data/$db)\" = '1000:1000:$file_mode'
  test -s /data/$db
  chmod 750 /data
"
docker start "$container" >/dev/null
healthy
stop
remove
fixture "$data" 'test "$(stat -c "%u:%g:%a" /data)" = 1000:1000:750'

echo 'Custom identity and umask with a fresh bind mount'
mkdir "$tmp/data"
bind="type=bind,source=$tmp/data,target=/data"
# Initialize the empty bind fixture as root, then let the actual launcher claim it.
fixture "$bind" 'chown 0:0 /data; chmod 755 /data'
start --mount "$bind" -e PUID=2345 -e PGID=2346 -e UMASK=077
inspect_identity 2345 2346 0077
stop
remove
if [[ $(uname -s) == Linux ]]; then
  fixture "$bind" "test \"\$(stat -c '%u:%g:%a' /data/$db)\" = 2345:2346:600"
else
  # Docker Desktop's file sharing can present host-mapped inode ownership.
  fixture "$bind" "test -s /data/$db"
fi
volume custom-id
custom_identity="type=volume,source=$prefix-custom-id,target=/data"
start --mount "$custom_identity" -e PUID=2345 -e PGID=2346 -e UMASK=077
inspect_identity 2345 2346 0077
stop
remove
fixture "$custom_identity" "test \"\$(stat -c '%u:%g:%a' /data/$db)\" = 2345:2346:600"

echo 'Initialization failures and migration with existing storage'
fail 'Match PUID/PGID' --mount "$data" -e PUID=2345 -e PGID=2346
fail 'PUID must be' --mount "$data" -e PUID=0
fail 'PGID must be' -e PGID=xyz
fail 'PGID must be' -e PGID=0
fail 'UMASK must be' -e UMASK=008
fail 'CHOWN_MODE must be' -e CHOWN_MODE=recursive
fail 'Cannot access' --mount "$data,readonly"
volume prepared
prepared="type=volume,source=$prefix-prepared,target=/data"
fail 'Cannot access' --mount "$prepared" -e CHOWN_MODE=none
fixture "$prepared" 'test "$(stat -c "%u:%g" /data)" = 0:0'
volume config
configuration="type=volume,source=$prefix-config,target=/config"
fixture "$configuration" 'printf sample >/config/config.txt'
fail 'PUID must be' --mount "$configuration" -e PUID=0
fixture "$configuration" 'test "$(stat -c "%u:%g" /config)" = 0:0'
start --mount "$data" --mount "$configuration" -e CHOWN_MODE=none
inspect_identity 1000 1000 0027
stop
remove
fixture "$configuration" 'test "$(cat /config/config.txt)" = sample'

fixture "$data" "chown 0:0 /data/$db; chmod 600 /data/$db"
fail 'Cannot access SQLite storage' --mount "$data"
fixture "$data" "chown 1000:1000 /data/$db"

echo 'Retain the existing database with the previous image identity and preserve an external mount'
volume external
external="type=volume,source=$prefix-external,target=/external"
fixture "$external" 'touch /external/sentinel; chmod 700 /external'
fixture "$data" "chown $legacy_uid:$legacy_gid /data /data/$db; if [ -e /data/$db.lock ]; then chown $legacy_uid:$legacy_gid /data/$db.lock; fi"
start --mount "$data" --mount "$external" -e PUID="$legacy_uid" -e PGID="$legacy_gid"
inspect_identity "$legacy_uid" "$legacy_gid" 0027
stop
remove
fixture "$external" 'test "$(stat -c "%u:%g:%a" /external)" = 0:0:700; test "$(stat -c "%u:%g" /external/sentinel)" = 0:0'
fixture "$data" "chown 1000:1000 /data /data/$db; if [ -e /data/$db.lock ]; then chown 1000:1000 /data/$db.lock; fi"

echo 'A crash terminates the supervised container'
start --mount "$data"
docker exec "$container" /bin/sh -ec 'kill -KILL "$(s6-svstat -o pid "/run/service/svc-$1")"' sh "$app"
for ((attempt=0; attempt<30; attempt++)); do
  if [[ $(docker inspect --format '{{.State.Running}}' "$container") == false ]]; then break; fi
  sleep 1
done
[[ $(docker inspect --format '{{.State.Running}}:{{.State.ExitCode}}' "$container") == false:137 ]]
remove

if [[ $app == cookindex ]]; then
  echo 'CookIndex retains its Python scraper and leaves the external import mount alone'
  volume imports
  imports="type=volume,source=$prefix-imports,target=/import,volume-nocopy"
  fixture "$imports" 'touch /import/sentinel; chmod 700 /import'
  start --mount "$custom_identity" --mount "$imports" -e PUID=2345 -e PGID=2346
  docker exec -i --user 2345:2346 "$container" /opt/venv/bin/python \
    -c "$(cat internal/app/recipe_scraper.py)" https://example.com/lemon-yogurt utf-8 \
    < internal/app/testdata/recipe-en.html | grep -F '"Title": "Lemon Yogurt"'
  stop
  remove
  fixture "$imports" 'test "$(stat -c "%u:%g:%a" /import)" = 0:0:700; test "$(stat -c "%u:%g" /import/sentinel)" = 0:0'
fi

echo 'Container integration tests passed'
