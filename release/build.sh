#!/bin/sh
# Copyright (c) 2026 Arsene Gandote
# Use of this source code is governed by the MIT License
# that can be found in the LICENSE file.

# Builds the server for the machine it runs on and packs it for a
# release: dist/larder-VERSION-SYSTEM-PROCESSOR.tar.gz, a zip on
# Windows, which holds the larder binary, the README and the LICENSE.
# The version is the one cmd/larder/info.snello gives, and TAG, when it
# is set, must be that version after a v.
#
# The release workflow runs it on a machine of each platform. The binary
# runs on systems as old as the one it is built on, so the workflow
# builds the Linux ones on Ubuntu 22.04. Needs Snello and clang.
#
#	sh release/build.sh
set -eu

snello=${SNELLO:-snello}
out=dist

fail() {
    echo "release/build.sh: $*" >&2
    exit 1
}

version=$(sed -n 's/^const version = "\(.*\)"$/\1/p' cmd/larder/info.snello)
[ -n "$version" ] || fail "cmd/larder/info.snello gives no version"
[ -z "${TAG:-}" ] || [ "$TAG" = "v$version" ] || fail "the tag is $TAG, and cmd/larder/info.snello says $version"

platform=$("$snello" version | sed 's/.* //') # linux/amd64, the last word
system=${platform%/*}
name=larder-$version-$system-${platform#*/}
binary=larder
[ "$system" != windows ] || binary=larder.exe

work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
mkdir -p "$out" "$work/$name"
"$snello" build -o "$work/$name/$binary" ./cmd/larder
cp README.md LICENSE "$work/$name/"

if [ "$system" = windows ]; then
    archive=$name.zip
    (cd "$work" && powershell.exe -NoProfile -Command "Compress-Archive -Path '$name' -DestinationPath '$archive'")
else
    archive=$name.tar.gz
    tar -czf "$work/$archive" -C "$work" "$name"
fi
mv -f "$work/$archive" "$out/$archive"
echo "release/build.sh: $out/$archive"
