#!/bin/bash
# Copyright (c) 2026 Arsene Gandote
# Use of this source code is governed by the MIT License
# that can be found in the LICENSE file.

# Checks the larder binary it is given before a release is published: it
# says its version, answers a client over TCP, and ends when it is asked
# to. Needs bash alone, whose /dev/tcp is the client.
#
#	bash release/smoke.sh PATH VERSION
set -euo pipefail

binary=$1
version=$2
port=${PORT:-16379}

fail() {
    echo "release/smoke.sh: $*" >&2
    exit 1
}

said=$("$binary" --version | tr -d '\r')
[ "$said" = "larder $version" ] || fail "--version printed: $said"

"$binary" --port "$port" &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT

connected=
for _ in $(seq 50); do
    if { exec 3<>"/dev/tcp/127.0.0.1/$port"; } 2>/dev/null; then
        connected=yes
        break
    fi
    sleep 0.1
done
[ -n "$connected" ] || fail "nothing listens on port $port after 5 seconds"

printf 'PING\r\nSET greeting hello\r\nGET greeting\r\n' >&3
for want in +PONG +OK '$5' hello; do
    read -r -t 5 got <&3 || fail "no answer, want $want"
    [ "${got%$'\r'}" = "$want" ] || fail "answered $got, want $want"
done
exec 3>&-

kill "$server"
wait "$server" || true
trap - EXIT
echo "release/smoke.sh: larder $version answers"
