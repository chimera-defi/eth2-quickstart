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

test_purge_does_not_follow_symlinked_protected_parent() {
    local work victim
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    victim="$work/victim"
    mkdir -p "$work/home/.lighthouse" "$victim" "$work/bin"
    printf 'important\n' > "$victim/data.txt"
    ln -s "$victim" "$work/home/.lighthouse/mainnet"
    cat > "$work/bin/whoami" <<'SH'
#!/bin/sh
echo eth
SH
    cat > "$work/bin/systemctl" <<'SH'
#!/bin/sh
if [ "$1" = is-active ] || [ "$1" = is-enabled ]; then exit 1; fi
exit 0
SH
    cat > "$work/bin/sudo" <<'SH'
#!/bin/sh
exec "$@"
SH
    chmod +x "$work/bin/whoami" "$work/bin/systemctl" "$work/bin/sudo"
    HOME="$work/home" PATH="$work/bin:$PATH" bash "$PURGE_SCRIPT" --confirm >/dev/null 2>&1
    [[ -f "$victim/data.txt" ]]
    [[ ! -e "$work/home/.lighthouse/mainnet" && ! -L "$work/home/.lighthouse/mainnet" ]]
}

echo "=========================================="
echo "Host Cleanup Test Suite"
echo "=========================================="

run_test "purge script supports host cleanup mode and preserves root secrets" test_purge_script_supports_host_mode
run_test "wrapper exposes cleanup-host command" test_wrapper_exposes_cleanup_host
run_test "purge does not follow symlinked protected parent" test_purge_does_not_follow_symlinked_protected_parent

print_summary
