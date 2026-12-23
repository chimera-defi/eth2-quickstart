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

setup_purge_env() {
    local work="$1"
    mkdir -p "$work/home/.ethereum/geth" "$work/bin"
    printf 'chaindata\n' > "$work/home/.ethereum/geth/state"
    cat > "$work/bin/whoami" <<'SH'
#!/bin/sh
echo eth
SH
    cat > "$work/bin/systemctl" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "${SYSTEMCTL_LOG:?}"
case "$1" in
    is-active|is-enabled) exit 0 ;;
esac
exit 0
SH
    cat > "$work/bin/sudo" <<'SH'
#!/bin/sh
exec "$@"
SH
    chmod +x "$work/bin/whoami" "$work/bin/systemctl" "$work/bin/sudo"
}

test_execution_scope_stops_mev_services() {
    local work output
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_purge_env "$work"
    output="$(HOME="$work/home" PATH="$work/bin:$PATH" SYSTEMCTL_LOG="$work/systemctl.log" \
        bash "$PURGE_SCRIPT" --scope=execution --dry-run --confirm 2>&1)"
    printf '%s\n' "$output" | grep -Fq "Would stop: mev"
    printf '%s\n' "$output" | grep -Fq "Would stop: commit-boost-pbs"
    printf '%s\n' "$output" | grep -Fq "Would stop: commit-boost-signer"
    printf '%s\n' "$output" | grep -Fq "Would stop: ethgas"
    printf '%s\n' "$output" | grep -Fq "Would disable: mev"
}

test_all_scope_does_not_stop_web_services() {
    local work output
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_purge_env "$work"
    output="$(HOME="$work/home" PATH="$work/bin:$PATH" SYSTEMCTL_LOG="$work/systemctl.log" \
        bash "$PURGE_SCRIPT" --dry-run --confirm 2>&1)"
    printf '%s\n' "$output" | grep -Fq "Would stop: eth1"
    printf '%s\n' "$output" | grep -Fq "Would stop: mev"
    if printf '%s\n' "$output" | grep -Eq "Would (stop|disable): (nginx|caddy)$"; then
        return 1
    fi
}

test_dry_run_does_not_prompt_for_confirmation() {
    local work output rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_purge_env "$work"
    output="$(HOME="$work/home" PATH="$work/bin:$PATH" SYSTEMCTL_LOG="$work/systemctl.log" \
        bash "$PURGE_SCRIPT" --dry-run < /dev/null 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]]
    printf '%s\n' "$output" | grep -Fq "DRY RUN MODE"
    printf '%s\n' "$output" | grep -Fq "Would delete:"
}

test_purge_refuses_unset_home() {
    local work output rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    output="$(env -u HOME PATH="/usr/bin:/bin" bash "$PURGE_SCRIPT" --dry-run --confirm 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]]
    printf '%s\n' "$output" | grep -Fq "HOME is not set"
}

test_purge_delete_failure_exits_nonzero() {
    local work output rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_purge_env "$work"
    cat > "$work/bin/rm" <<'SH'
#!/bin/sh
exit 1
SH
    chmod +x "$work/bin/rm"
    output="$(HOME="$work/home" PATH="$work/bin:$PATH" SYSTEMCTL_LOG="$work/systemctl.log" \
        bash "$PURGE_SCRIPT" --confirm 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]]
    [[ -f "$work/home/.ethereum/geth/state" ]]
    printf '%s\n' "$output" | grep -Fq "Failed to delete"
    grep -q "disable" "$work/systemctl.log"
}

test_purge_stop_failure_aborts_before_deleting() {
    local work output rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_purge_env "$work"
    cat > "$work/bin/systemctl" <<'SH'
#!/bin/sh
case "$1" in
    is-active|is-enabled) exit 0 ;;
    stop) exit 1 ;;
esac
exit 0
SH
    chmod +x "$work/bin/systemctl"
    output="$(HOME="$work/home" PATH="$work/bin:$PATH" SYSTEMCTL_LOG="$work/systemctl.log" \
        bash "$PURGE_SCRIPT" --confirm 2>&1)" || rc=$?
    [[ "$rc" -ne 0 ]]
    [[ -f "$work/home/.ethereum/geth/state" ]]
    printf '%s\n' "$output" | grep -Fq "Failed to stop eth1"
}

echo "=========================================="
echo "Host Cleanup Test Suite"
echo "=========================================="

run_test "purge script supports host cleanup mode and preserves root secrets" test_purge_script_supports_host_mode
run_test "wrapper exposes cleanup-host command" test_wrapper_exposes_cleanup_host
run_test "purge does not follow symlinked protected parent" test_purge_does_not_follow_symlinked_protected_parent
run_test "execution scope stops MEV services before purging their dirs" test_execution_scope_stops_mev_services
run_test "all scope does not stop web services" test_all_scope_does_not_stop_web_services
run_test "dry-run does not prompt for confirmation" test_dry_run_does_not_prompt_for_confirmation
run_test "purge refuses unset HOME" test_purge_refuses_unset_home
run_test "purge delete failure exits nonzero" test_purge_delete_failure_exits_nonzero
run_test "purge stop failure aborts before deleting" test_purge_stop_failure_aborts_before_deleting

print_summary
