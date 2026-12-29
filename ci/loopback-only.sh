#!/usr/bin/env bash
# Fail closed before running any consumer or test peer.
set -euo pipefail
exec unshare -Urn sh -eu -c '
    ip link set lo up
    test "$(ip -o link show | cut -d" " -f2)" = lo:
    test -z "$(ip -4 route show default)"
    test -z "$(ip -6 route show default)"
    ip -br link
    exec "$@"
' loopback-only "$@"
