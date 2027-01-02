#!/bin/bash

# Shared client detection helpers for validator utility scripts.

get_validator_exec_start() {
    systemctl show validator --property=ExecStart --value 2>/dev/null || true
}

# Returns the validator client binary path from the validator systemd service.
get_client_binary() {
    local exec_start path
    exec_start=$(get_validator_exec_start)
    [[ -n "$exec_start" ]] || return 0
    # systemd prints ExecStart as a structured value:
    #   { path=/usr/bin/lighthouse ; argv[]=/usr/bin/lighthouse vc ... ; ... }
    # Extract the path field instead of taking the leading "{" as the binary.
    if [[ "$exec_start" =~ path=([^[:space:];}]+) ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi
    # Fallback for plain "ExecStart=/path --flag" or a raw path line.
    path=$(printf '%s\n' "$exec_start" | awk '{print $1}')
    path="${path#ExecStart=}"
    printf '%s\n' "$path"
}

detect_client() {
    local exec_start
    exec_start=$(get_validator_exec_start)
    if [[ -z "$exec_start" ]]; then
        echo "unknown"
        return
    fi
    if echo "$exec_start"   | grep -qi "lighthouse"; then echo "lighthouse"
    elif echo "$exec_start" | grep -qi "prysm";      then echo "prysm"
    elif echo "$exec_start" | grep -qi "teku";       then echo "teku"
    elif echo "$exec_start" | grep -qi "lodestar";   then echo "lodestar"
    elif echo "$exec_start" | grep -qi "nimbus";     then echo "nimbus"
    elif echo "$exec_start" | grep -qi "grandine";   then echo "grandine"
    else echo "unknown"
    fi
}

# Returns the beacon REST API URL for the detected consensus client.
detect_beacon_url() {
    if [[ -n "${BEACON_URL:-}" ]]; then
        printf '%s\n' "${BEACON_URL%/}"
        return 0
    fi
    local exec_start
    exec_start=$(systemctl show cl --property=ExecStart --value 2>/dev/null || true)
    local port="5052"
    if echo "$exec_start" | grep -qi "teku"; then
        port="5051"
    elif echo "$exec_start" | grep -qi "lodestar"; then
        port="9596"
    elif echo "$exec_start" | grep -qi "prysm"; then
        # Prysm serves the standard Beacon API on its HTTP/gRPC-gateway port,
        # which defaults to 3500 (the 4000 port is Prysm's legacy gRPC API).
        port="3500"
    fi
    echo "http://127.0.0.1:${port}"
}

# True only when the node says it is syncing; what it reads then may be old.
_beacon_is_syncing() {
    local beacon_url="$1"
    local response
    response=$(curl -sf --max-time 10 "$beacon_url/eth/v1/node/syncing" 2>/dev/null || true)
    [[ -n "$response" ]] || return 1
    printf '%s' "$response" | python3 -c '
import json, sys
try:
    payload = json.load(sys.stdin)
except Exception:
    sys.exit(1)
data = payload.get("data", payload) if isinstance(payload, dict) else {}
if isinstance(data, dict) and data.get("is_syncing") is True:
    sys.exit(0)
sys.exit(1)
'
}
