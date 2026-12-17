#!/bin/sh
# Copyright (c) 2026 Arsene Gandote
# Use of this source code is governed by the MIT License
# that can be found in the LICENSE file.

# Writes the notes of the release that TAG names, which the release
# workflow publishes: what changed, how to install it, and each archive
# of dist/SHA256SUMS with its checksum.
#
# What changed is the version's section of CHANGELOG.md when there is
# one, and otherwise the commits since the tag before, by the type that
# a Conventional Commit begins with: breaking changes, then what was
# added, fixed and made faster. The other types change nothing for
# someone who runs Larder and are left out. A pre-release starts from the
# tag before it, and a release from the release before it.
#
#	sh release/notes.sh v0.1.0 > notes.md
set -eu

tag=$1
version=${tag#v}
repo=Tochemey/larder
at=HEAD
if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then at=$tag; fi

# before is the tag this release comes after, or nothing for the first.
case $version in
    *-*) before=$(git describe --tags --abbrev=0 --match 'v*' "$at^" 2>/dev/null || true) ;;
    *) before=$(git describe --tags --abbrev=0 --match 'v*' --exclude '*-*' "$at^" 2>/dev/null || true) ;;
esac

section=$(awk -v heading="## $tag" 'index($0, "## ") == 1 { found = $0 == heading || index($0, heading " ") == 1; next } found' CHANGELOG.md)
if [ -n "$section" ]; then
    printf '%s\n' "$section" | sed '/./,$!d' # without the blank lines it begins with
else
    unit=$(printf '\037')   # parts a commit's subject and body
    record=$(printf '\036') # ends a commit
    git log --no-merges --format="%s$unit%b$record" "${before:+$before..}$at" | awk -v RS="$record" -F"$unit" '
        {
            subject = $1
            sub(/^\n/, "", subject)
            if (!match(subject, /^[a-z]+(\([^)]*\))?!?: /)) next
            head = substr(subject, 1, RLENGTH)
            text = substr(subject, RLENGTH + 1)
            type = head
            sub(/[(!:].*/, "", type)
            line = "- " toupper(substr(text, 1, 1)) substr(text, 2) "\n"
            if (head ~ /!/ || $2 ~ /(^|\n)BREAKING[ -]CHANGE: /) type = "breaking"
            lines[type] = lines[type] line
        }
        END {
            count = split("breaking feat fix perf", types, " ")
            split("Breaking changes,Added,Fixed,Faster", titles, ",")
            for (i = 1; i <= count; i++) if (types[i] in lines) { printf "%s### %s\n\n%s", gap, titles[i], lines[types[i]]; gap = "\n" }
            if (gap == "") print "Nothing changed for someone who runs Larder."
        }'
fi

cat <<END

### Install

Linux and macOS:

\`\`\`sh
curl -fsSL https://raw.githubusercontent.com/$repo/$tag/release/install.sh | LARDER_VERSION=$version sh
\`\`\`

Windows, in PowerShell:

\`\`\`powershell
\$env:LARDER_VERSION = '$version'; irm https://raw.githubusercontent.com/$repo/$tag/release/install.ps1 | iex
\`\`\`

### Archives

| Archive | SHA-256 |
|---|---|
END
awk -v from="https://github.com/$repo/releases/download/$tag" '{ printf "| [%s](%s/%s) | `%s` |\n", $2, from, $2, $1 }' dist/SHA256SUMS

if [ -n "$before" ]; then
    printf '\nEvery commit: https://github.com/%s/compare/%s...%s\n' "$repo" "$before" "$tag"
fi
