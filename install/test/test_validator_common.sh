#!/bin/bash
# Unit tests for install/utils/validator_common.sh (detect_client / detect_beacon_url).
# systemctl is stubbed with a shell function, so nothing on the host is queried.
set -Eeuo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../utils/validator_common.sh
source "$PROJECT_ROOT/install/utils/validator_common.sh"
PASS=0
FAIL=0
STUB_EXEC_START=""
STUB_STATUS=0
# The helpers run systemctl in a command substitution (a subshell), so the
# queried unit name is recorded in a file rather than a variable.
UNIT_LOG="$(mktemp /tmp/vcommon_XXXXXX)"
trap 'rm -f "$UNIT_LOG"' EXIT
# The helpers call `systemctl show <unit> --property=ExecStart --value`.
systemctl() {
    printf '%s' "$2" > "$UNIT_LOG"
    [[ "$STUB_STATUS" -eq 0 ]] || return "$STUB_STATUS"
    printf '%s\n' "$STUB_EXEC_START"
}
# check(expected, label, function, exec_start, [status])
check() {
    local expected="$1" label="$2" fn="$3"
    STUB_EXEC_START="$4"
    STUB_STATUS="${5:-0}"
    local got
    got=$("$fn")
    if [[ "$got" == "$expected" ]]; then
        echo "PASS: $label (got $got)"; PASS=$((PASS+1))
    else
        echo "FAIL: $label (expected $expected, got $got)"; FAIL=$((FAIL+1))
    fi
}
check lighthouse "client lighthouse" detect_client "{ path=/usr/local/bin/lighthouse ; argv[]=/usr/local/bin/lighthouse vc }"
check prysm      "client prysm"      detect_client "{ argv[]=/home/eth/prysm/prysm.sh validator }"
check teku       "client teku (case-insensitive)" detect_client "{ argv[]=/opt/Teku/bin/TEKU validator-client }"
check lodestar   "client lodestar"   detect_client "{ argv[]=/opt/lodestar/lodestar validator }"
check nimbus     "client nimbus"     detect_client "{ argv[]=/opt/nimbus/nimbus_validator_client }"
check grandine   "client grandine"   detect_client "{ argv[]=/opt/grandine/grandine --validator }"
check unknown    "client unrecognised binary" detect_client "{ argv[]=/usr/bin/sleep infinity }"
check unknown    "client unit missing (empty ExecStart)" detect_client ""
check unknown    "client systemctl fails" detect_client "ignored" 1
: > "$UNIT_LOG"; STUB_STATUS=0; STUB_EXEC_START=""; detect_client >/dev/null
if [[ "$(cat "$UNIT_LOG")" == "validator" ]]; then
    echo "PASS: detect_client reads the validator unit"; PASS=$((PASS+1))
else
    echo "FAIL: detect_client read unit '$(cat "$UNIT_LOG")'"; FAIL=$((FAIL+1))
fi
check http://127.0.0.1:5051 "beacon teku"       detect_beacon_url "{ argv[]=/opt/teku/bin/teku }"
check http://127.0.0.1:9596 "beacon lodestar"   detect_beacon_url "{ argv[]=/opt/lodestar/lodestar beacon }"
check http://127.0.0.1:3500 "beacon prysm"      detect_beacon_url "{ argv[]=/home/eth/prysm/prysm.sh beacon-chain }"
check http://127.0.0.1:5052 "beacon lighthouse" detect_beacon_url "{ argv[]=/usr/local/bin/lighthouse bn }"
check http://127.0.0.1:5052 "beacon systemctl fails -> default port" detect_beacon_url "ignored" 1
: > "$UNIT_LOG"; STUB_STATUS=0; STUB_EXEC_START=""; detect_beacon_url >/dev/null
if [[ "$(cat "$UNIT_LOG")" == "cl" ]]; then
    echo "PASS: detect_beacon_url reads the cl unit"; PASS=$((PASS+1))
else
    echo "FAIL: detect_beacon_url read unit '$(cat "$UNIT_LOG")'"; FAIL=$((FAIL+1))
fi
# Shared ExecStart lookup feeds both detect_client and get_client_binary.
: > "$UNIT_LOG"; STUB_STATUS=0; STUB_EXEC_START="{ path=/home/eth/lighthouse/lighthouse ; argv[]=/home/eth/lighthouse/lighthouse vc }"
if [[ "$(get_validator_exec_start)" == "$STUB_EXEC_START" && "$(cat "$UNIT_LOG")" == "validator" && "$(get_client_binary)" == "/home/eth/lighthouse/lighthouse" ]]; then
    echo "PASS: shared validator ExecStart lookup"; PASS=$((PASS+1))
else
    echo "FAIL: shared validator ExecStart lookup"; FAIL=$((FAIL+1))
fi
echo "=== validator_common: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
