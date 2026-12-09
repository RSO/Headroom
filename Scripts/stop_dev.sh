#!/bin/bash
# Quits the Headroom instances built in this checkout (`swift run` and
# dist/Headroom.app) and leaves the instances of other checkouts running.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd -P)"

for pid in $(pgrep -x Headroom || true); do
    # The first mapped file is the executable, as an absolute path however
    # the process was started.
    exe="$(lsof -a -p "$pid" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)"
    case "$exe" in
        "$ROOT/.build/"* | "$ROOT/dist/"*)
            kill "$pid"
            echo "Stopped Headroom ($pid)"
            ;;
    esac
done
