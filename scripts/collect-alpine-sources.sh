#!/bin/sh
# Run in an Alpine build stage with git, curl, and abuild installed.
set -eu
database=$1
destination=$2
mkdir -p "$destination"
destination=$(realpath "$destination")
alpine_release=$(cut -d. -f1,2 /etc/alpine-release)
# Prefer the official Alpine mirror; abuild falls back to the recipe URL.
export DISTFILES_MIRROR="https://distfiles.alpinelinux.org/distfiles/v$alpine_release"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

awk -v RS='' -F '\n' '
    BEGIN { print "Package\tVersion\tOrigin\tAports commit\tLicense" }
    {
        package = version = origin = commit = license = ""
        for (i = 1; i <= NF; i++) {
            value = substr($i, 3)
            if ($i ~ /^P:/) package = value
            if ($i ~ /^V:/) version = value
            if ($i ~ /^o:/) origin = value
            if ($i ~ /^c:/) commit = value
            if ($i ~ /^L:/) license = value
        }
        if (package == "") next
        if (origin == "" || commit == "" || license == "" || version == "") exit 1
        print package "\t" version "\t" origin "\t" commit "\t" license
    }
' "$database" > "$destination/packages.tsv"

git init --quiet "$work/aports"
git -C "$work/aports" remote add origin https://github.com/alpinelinux/aports.git
git -C "$work/aports" config remote.origin.promisor true
git -C "$work/aports" config remote.origin.partialclonefilter blob:none

tail -n +2 "$destination/packages.tsv" | cut -f3,4 | sort -u > "$work/origins"
while read -r origin commit; do
    git -C "$work/aports" fetch --quiet --depth=1 --filter=blob:none origin "$commit"
    package=$destination/$origin-$commit
    mkdir -p "$package/distfiles"
    recipe=
    for repository in main community testing; do
        if git -C "$work/aports" cat-file -e "$commit:$repository/$origin/APKBUILD"; then
            recipe="$repository/$origin"
            break
        fi
    done
    if [ -z "$recipe" ]; then
        printf 'Alpine recipe for %s not found at %s\n' "$origin" "$commit" >&2
        exit 1
    fi
    git -C "$work/aports" archive --output="$work/package.tar" "$commit" "$recipe"
    tar -xf "$work/package.tar" -C "$package"
    mkdir -p "$work/recipes/$origin-$commit"
    tar -xf "$work/package.tar" -C "$work/recipes/$origin-$commit"
    (
        cd "$work/recipes/$origin-$commit/$recipe"
        if [ "$origin" = apk-tools ]; then
            # GitLab may block abuild's wget request for this archive.
            # Preload the same recipe source with curl and let abuild check its hash.
            archive_url=$(set +u; . ./APKBUILD; printf '%s\n' "$source" | tr ' ' '\n' |
                sed -n 's|^\(https://gitlab.alpinelinux.org/alpine/apk-tools/-/archive/.*\.tar\.gz\)$|\1|p')
            if [ -n "$archive_url" ] && curl --fail --silent --show-error --location \
                --retry 3 --max-time 60 --output "$work/apk-tools.tar.gz" "$archive_url?download=1"; then
                mv "$work/apk-tools.tar.gz" "$package/distfiles/${archive_url##*/}"
            fi
        fi
        abuild -F -s "$package/distfiles" verify
    )
    if [ "$origin" = openssl ]; then
        # OpenSSL is Apache-licensed. Bundle its notices without the source tarball.
        set -- "$package"/distfiles/openssl-*.tar.gz
        [ "$#" -eq 1 ] && [ -f "$1" ]
        tar -tf "$1" > "$work/openssl-files"
        awk -F/ 'NF == 2 && $2 ~ /^(LICENSE|NOTICE)([.]|$)/ { print }' \
            "$work/openssl-files" > "$work/openssl-notices"
        [ -s "$work/openssl-notices" ]
        while IFS= read -r notice; do
            tar -xOf "$1" "$notice" > "$package/${notice##*/}"
        done < "$work/openssl-notices"
        rm "$1"
    fi
done < "$work/origins"
