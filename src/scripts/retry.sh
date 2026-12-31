#!/usr/bin/env bash
# Run a command that downloads or installs, up to three times: CI's steps
# that make a machine ready (.github/workflows/ci.yml). Never a test: one
# that passes the second time has shown a fault, and a retry would hide
# it. src/tidy.zig ("tidy ci workflow") holds the commands given to this.
#
# Usage: bash src/scripts/retry.sh COMMAND...
set -u

[ $# -gt 0 ] || { echo "retry: no command" >&2; exit 2; }
for attempt in 1 2 3; do
    "$@" && exit 0
    code=$?
    echo "retry: attempt $attempt of 3 failed with $code: $*" >&2
    [ "$attempt" = 3 ] || sleep "${RETRY_WAIT_S:-10}"
done
exit "$code"
