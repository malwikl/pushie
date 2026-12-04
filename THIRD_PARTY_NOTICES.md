# Third-party notices

Pushie's own code is distributed under the MIT License in `LICENSE`.
Third-party software retains its upstream terms.

## Go binaries

The accompanying `licenses/go/` and `licenses/modules/` directories contain
the Go toolchain's license and patent grant and the upstream licenses and notices
for the modules used by the accompanying binary. The Docker image keeps these
files in `/usr/share/doc/pushie/`. The local build scripts put notices beside
each binary in its own `*-licenses/` directory. Keep the matching directory
with the binary when redistributing it.

The direct dependencies are AuthKit (MIT), Web Push Go (MIT), Go WebAuthn
(BSD-3-Clause), and modernc SQLite (BSD-3-Clause, with a public-domain SQLite
engine). The modernc
notices cover bundled code and its upstream authors. Transitive code includes
MIT, BSD-family and Apache-2.0 components.

## Alpine runtime

The Docker image includes the installed Alpine package manifest at
`/usr/share/doc/pushie/alpine-sources/packages.tsv`. The rest of that directory
contains the matching Alpine aports recipes, patches and build files, and the
verified upstream distfiles. The OpenSSL directory carries its Apache license
and upstream notices. The bundle includes the corresponding source for the
GPL-covered packages such as BusyBox and apk-tools and the source for the MPL
certificate bundle. To retrieve the notices and sources for an image, run:

```sh
container=$(docker create ghcr.io/malwikl/pushie:VERSION)
docker cp "$container:/usr/share/doc/pushie" ./pushie-distribution-notices
docker rm "$container"
```

Replace `VERSION` with the published image tag. Use Docker's `--platform`
option with `docker create` to select the architecture if needed. The
package manifest records each exact installed version and aports commit.

The runtime uses [LinuxServer.io Alpine](https://github.com/linuxserver/docker-baseimage-alpine) and its inherited [s6-overlay](https://github.com/just-containers/s6-overlay). These components retain their upstream license terms and notices.
