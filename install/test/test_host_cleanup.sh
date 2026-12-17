#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"
PURGE_SCRIPT="$PROJECT_ROOT/install/utils/purge_ethereum_data.sh"
WRAPPER_SCRIPT="$PROJECT_ROOT/scripts/eth2qs.sh"

test_purge_script_supports_host_mode() {
    grep -Fq -- '--host' "$PURGE_SCRIPT" &&
        grep -Fq '/root/.ethereum' "$PURGE_SCRIPT" &&
        grep -Fq '/root/.eth2/network-keys' "$PURGE_SCRIPT"
}

test_wrapper_exposes_cleanup_host() {
    grep -Fq 'cleanup-host)' "$WRAPPER_SCRIPT" &&
        grep -Fq 'cleanup-host [args...]' "$WRAPPER_SCRIPT" &&
        grep -Fq 'purge_ethereum_data.sh" --host "$@"' "$WRAPPER_SCRIPT"
}

echo "=========================================="
echo "Host Cleanup Test Suite"
echo "=========================================="

run_test "purge script supports host cleanup mode and preserves root secrets" test_purge_script_supports_host_mode
run_test "wrapper exposes cleanup-host command" test_wrapper_exposes_cleanup_host

print_summary
