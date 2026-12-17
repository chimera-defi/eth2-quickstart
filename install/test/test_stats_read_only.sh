#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"
STATS_SCRIPT="$PROJECT_ROOT/install/utils/stats.sh"
STATS_JSON_SCRIPT="$PROJECT_ROOT/install/utils/stats_json.py"
COMMON_MONITOR_SCRIPT="$PROJECT_ROOT/install/utils/monitor_common.py"

# shellcheck disable=SC2317
test_stats_does_not_invoke_prysm_bootstrap_script() {
    local pattern="\\\$HOME/prysm/prysm\\.sh.*(beacon-chain|validator).*(-version|--version)"
    ! grep -Eq "$pattern" "$COMMON_MONITOR_SCRIPT"
}

# shellcheck disable=SC2317
test_stats_uses_local_prysm_binary_discovery() {
    grep -Fq 'find_prysm_binary' "$COMMON_MONITOR_SCRIPT" &&
        grep -Fq 'bootstrap script present, local binary not downloaded' "$COMMON_MONITOR_SCRIPT"
}

test_stats_supports_json_mode() {
    local fixture='{"summary":{"status":"pass","issues_detected":0},"issues":[]}'
    local output

    output="$(ETH2QS_STATS_FIXTURE="$fixture" bash "$STATS_SCRIPT" --json)"

    grep -Fq 'stats_json.py' "$STATS_SCRIPT" &&
        grep -Fq -- '--json' "$STATS_JSON_SCRIPT" &&
        printf '%s' "$output" | python3 -c '
import json
import sys

payload = json.load(sys.stdin)
if payload.get("summary", {}).get("status") != "pass":
    raise SystemExit(1)
'
}

echo "=========================================="
echo "Stats Read-Only Test Suite"
echo "=========================================="

run_test "stats does not invoke prysm bootstrap script for version checks" test_stats_does_not_invoke_prysm_bootstrap_script
run_test "stats uses local Prysm binary discovery only" test_stats_uses_local_prysm_binary_discovery
run_test "stats supports machine-readable json mode" test_stats_supports_json_mode

print_summary
