# Distroless candidate

This is a local, opt-in build. The standard image, release workflow and tags are unchanged.
Use a scratch checkout with synthetic configuration in `.env` and an empty `./shared-data`
directory, already writable by the configured user. To test an upgrade, use a secured copy of
your existing data with no other container using that copy. Stop the regular service first if
using its port or container name. Do not copy production secrets into a build context.

```sh
docker compose -f compose.distroless.yml up --build --wait
docker compose -f compose.distroless.yml down
```

Set `PUID` and `PGID` in the Compose environment to match existing host storage (default
1000:1000). Both must be non-root. Compose passes the numeric IDs to Docker: the application
does not run as root, initialize credentials or recursively change permissions. There is no
s6, BusyBox or shell. The candidate uses a fixed umask of 027. Keep storage paths and
development credentials separate from production. Roll back by stopping the candidate and
starting the unchanged original Compose file against the original data and settings.

Native amd64 and ARM64 tests and scanners must pass before any promotion.
