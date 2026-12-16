#!/bin/bash
# Regression test: run_rehearsal.sh reports "port in use" only after
# checking the port, and does not guess at a busy-port cause.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REHEARSAL="$SCRIPT_DIR/run_rehearsal.sh"
TMP="$(mktemp -d)"
HOLDER_PID=""
cleanup() {
    if [[ -n "$HOLDER_PID" ]]; then
        kill "$HOLDER_PID" 2>/dev/null || true
        wait "$HOLDER_PID" 2>/dev/null || true
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT

hold_port() {
    local port="$1" ready="$2"
    python3 - "$port" "$ready" <<'PYPORT' &
import socket, sys, time
port, ready = int(sys.argv[1]), sys.argv[2]
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen()
with open(ready, "w") as fh:
    fh.write("ready\n")
time.sleep(30)
PYPORT
    HOLDER_PID=$!
    local _
    for _ in $(seq 50); do
        [[ -f "$ready" ]] && return 0
        sleep 0.1
    done
    echo "failed to hold port $port" >&2
    return 1
}

fail=0
for port in 19000 19001; do
    ready="$TMP/ready-$port"
    hold_port "$port" "$ready" || { fail=1; break; }
    output=""
    rc=0
    output="$(bash "$REHEARSAL" "$TMP/out-$port.txt" 2>&1)" || rc=$?
    kill "$HOLDER_PID" 2>/dev/null || true
    wait "$HOLDER_PID" 2>/dev/null || true
    HOLDER_PID=""
    if [[ $rc -eq 0 ]]; then
        echo "FAIL: rehearsal succeeded with port $port in use" >&2
        fail=1
    elif ! printf '%s\n' "$output" | grep -qF "port $port is already in use"; then
        echo "FAIL: expected port-in-use message for $port, got: $output" >&2
        fail=1
    elif printf '%s\n' "$output" | grep -qF "busy"; then
        echo "FAIL: output still guesses 'busy' for port $port: $output" >&2
        fail=1
    else
        echo "PASS: port $port in use reported without overclaiming"
    fi
done

exit "$fail"
