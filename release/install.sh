#!/bin/sh
# Copyright (c) 2026 Arsene Gandote
# Use of this source code is governed by the MIT License
# that can be found in the LICENSE file.

# Installs Larder on Linux or macOS from a release:
#
#	curl -fsSL https://raw.githubusercontent.com/Tochemey/larder/main/release/install.sh | sh
#
# It downloads the archive for this system and processor, of the latest
# release, of the newest pre-release while there is no release yet, or of
# the one LARDER_VERSION names, checks it against the release's
# SHA256SUMS, and puts the larder binary into ~/.local/bin, or into
# LARDER_INSTALL. Run again, it upgrades; removing the binary
# uninstalls. Needs curl and tar.
set -eu

repo=Tochemey/larder
directory=${LARDER_INSTALL:-$HOME/.local/bin}

say() { printf 'install.sh: %s\n' "$*"; }
fail() {
    say "$*" >&2
    exit 1
}
fetch() { curl -fsSL --proto '=https' --retry 3 "$@"; }

command -v curl >/dev/null 2>&1 || fail "needs curl"
command -v tar >/dev/null 2>&1 || fail "needs tar"

case $(uname -s) in
    Linux) system=linux ;;
    Darwin) system=darwin ;;
    *) fail "no release for $(uname -s): Windows installs with install.ps1" ;;
esac
case $(uname -m) in
    x86_64 | amd64) processor=amd64 ;;
    aarch64 | arm64) processor=arm64 ;;
    *) fail "no release for a $(uname -m) processor" ;;
esac
if [ "$system" = darwin ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = 1 ]; then
    processor=arm64 # a shell under Rosetta says x86_64 of an Apple processor
fi

if [ -n "${LARDER_VERSION:-}" ]; then
    tag=v${LARDER_VERSION#v}
else # the page of the latest release is at its tag
    latest=$(fetch -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest") || fail "cannot reach https://github.com/$repo/releases"
    tag=${latest##*/}
    case $tag in
        v*) ;;
        *) # no release yet: the newest pre-release, which that page leaves out
            newest=$(fetch "https://api.github.com/repos/$repo/releases?per_page=1") || fail "GitHub did not say what the newest release is: name one, LARDER_VERSION=0.1.0"
            tag=$(printf '%s\n' "$newest" | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)
            [ -n "$tag" ] || fail "there is no release yet at https://github.com/$repo/releases"
            ;;
    esac
fi

name=larder-${tag#v}-$system-$processor
archive=$name.tar.gz
from=https://github.com/$repo/releases/download/$tag
work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT

say "downloading $from/$archive"
fetch -o "$work/$archive" "$from/$archive" || fail "release $tag has no $archive"
fetch -o "$work/SHA256SUMS" "$from/SHA256SUMS" || fail "release $tag has no SHA256SUMS"

want=$(awk -v name="$archive" '$2 == name { print $1 }' "$work/SHA256SUMS")
if command -v sha256sum >/dev/null 2>&1; then
    got=$(sha256sum "$work/$archive")
else
    got=$(shasum -a 256 "$work/$archive")
fi
[ -n "$want" ] && [ "${got%% *}" = "$want" ] || fail "$archive does not match the release's SHA256SUMS"

tar -xzf "$work/$archive" -C "$work"
mkdir -p "$directory"
cp "$work/$name/larder" "$directory/larder.new"
chmod 755 "$directory/larder.new"
if ! version=$("$directory/larder.new" --version); then # the one installed before stays
    rm -f "$directory/larder.new"
    fail "$name does not start on this machine: it needs macOS 14.4, or a Linux with glibc 2.35, or later"
fi
mv -f "$directory/larder.new" "$directory/larder" # a server that runs keeps the binary it started with
say "installed $version into $directory"
case ":$PATH:" in
    *":$directory:"*) ;;
    *) say "add $directory to your PATH to run larder by its name" ;;
esac
