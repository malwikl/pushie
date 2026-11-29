#!/bin/sh
# Run from the Go module with the same target and CGO settings as go build.
set -eu
destination=$1
shift
mkdir -p "$destination/modules"
goroot=$(go env GOROOT)
# Some packaged Go toolchains put LICENSE next to libexec.
go_license=$goroot/LICENSE
if [ ! -f "$go_license" ]; then
    go_license=$goroot/../LICENSE
fi
mkdir -p "$destination/go"
cp "$go_license" "$destination/go/LICENSE"
cp "$goroot/PATENTS" "$destination/go/"
packages=$(go list -mod=readonly -deps -f '{{if .Standard}}{{.ImportPath}} {{.Dir}}{{else}}{{with .Module}}{{if not .Main}}{{.Path}} {{.Dir}}{{end}}{{end}}{{end}}' "$@")
packages=$(printf '%s\n' "$packages" | sort -u)
while read -r module directory; do
    [ -n "$module" ] || continue
    case "$directory" in
        "$goroot"/src/vendor/*)
            # Standard-library vendoring keeps notices at the module root.
            while [ ! -f "$directory/LICENSE" ]; do
                directory=${directory%/*}
                [ "$directory" != "$goroot/src/vendor" ] || break
            done
            [ -f "$directory/LICENSE" ] || continue
            target=$destination/go/vendor/${directory#"$goroot/src/vendor/"}
            ;;
        "$goroot"/src/*)
            [ -f "$directory/LICENSE" ] || continue
            target=$destination/go/${directory#"$goroot/src/"}
            ;;
        *)
            target=$destination/modules/$module
            ;;
    esac
    mkdir -p "$target"
    found=false
    for file in "$directory"/LICENSE* "$directory"/COPYING* "$directory"/NOTICE* "$directory"/PATENTS*; do
        [ -f "$file" ] || continue
        cp -f "$file" "$target/"
        found=true
    done
    if [ "$found" = false ]; then
        printf 'No license files found for %s\n' "$module" >&2
        exit 1
    fi
    if [ -f "$directory/mersenne/LICENSE" ]; then
        mkdir -p "$target/mersenne"
        cp -f "$directory/mersenne/LICENSE" "$target/mersenne/"
    fi
done <<EOF_MODULES
$packages
EOF_MODULES
