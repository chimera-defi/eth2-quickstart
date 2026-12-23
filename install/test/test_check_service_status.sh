#!/bin/bash
# Regression tests for check_service_status().
#
# Guards a SIGPIPE/pipefail race: `systemctl list-unit-files | grep -q ...` looks
# harmless, but grep -q exits at its first match and closes the pipe. systemctl then
# dies with SIGPIPE (exit 141), and `set -o pipefail` surfaces 141 as the pipeline's
# status — so an INSTALLED unit intermittently reports as "not_installed".
#
# That misreport feeds lib/install_planner.sh, so ensure.sh/plan.sh could classify a
# fully provisioned host as needing Phase 2, and doctor.sh could report a healthy
# service as absent. Measured on a live node before the fix: 23/40 calls wrong.
#
# Every other test in this suite stubs check_service_status out, so nothing exercised
# the real implementation. These tests do.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

# shellcheck source=../../lib/common_functions.sh
source "$PROJECT_ROOT/lib/common_functions.sh"

SANDBOX="$(mktemp -d)"
cleanup() { rm -rf "$SANDBOX"; }
trap cleanup EXIT

# Build a systemctl stub. The listing is deliberately far larger than a pipe buffer
# (64 KiB on Linux) and puts the unit of interest FIRST, so any consumer that exits
# early leaves the writer blocked mid-write — the exact condition that produced SIGPIPE.
# STUB_ACTIVE / STUB_ENABLED select the is-active / is-enabled outcome.
write_systemctl_stub() {
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
case "${1:-}" in
    list-unit-files)
        echo "UNIT FILE                                  STATE"
        echo "eth1.service                               enabled"
        awk 'BEGIN { for (i = 0; i < 20000; i++) printf "filler-%05d.service                       enabled\n", i }'
        echo "1 unit files listed."
        ;;
    is-active)
        [[ "${STUB_ACTIVE:-1}" == "1" ]] && exit 0
        exit 3
        ;;
    is-enabled)
        [[ "${STUB_ENABLED:-1}" == "1" ]] && exit 0
        exit 1
        ;;
esac
exit 0
STUB
    chmod +x "$SANDBOX/systemctl"
}

# An installed unit must never intermittently read as not_installed. Repeat enough
# times that a race shows up: pre-fix this failed well over half the time.
test_installed_unit_is_stable() {
    local i status wrong=0
    for i in $(seq 1 40); do
        status="$(PATH="$SANDBOX:$PATH" check_service_status eth1)"
        if [[ "$status" == "not_installed" ]]; then
            wrong=$((wrong + 1))
        fi
    done

    if (( wrong > 0 )); then
        echo "  ERROR: eth1 reported not_installed in $wrong/40 calls (unit IS present)"
        return 1
    fi
    return 0
}

test_running_unit_reports_running() {
    local status
    status="$(PATH="$SANDBOX:$PATH" STUB_ACTIVE=1 check_service_status eth1)"
    [[ "$status" == "running" ]] || { echo "  ERROR: expected running, got '$status'"; return 1; }
}

test_stopped_but_enabled_unit() {
    local status
    status="$(PATH="$SANDBOX:$PATH" STUB_ACTIVE=0 STUB_ENABLED=1 check_service_status eth1)"
    [[ "$status" == "stopped" ]] || { echo "  ERROR: expected stopped, got '$status'"; return 1; }
}

test_disabled_unit() {
    local status
    status="$(PATH="$SANDBOX:$PATH" STUB_ACTIVE=0 STUB_ENABLED=0 check_service_status eth1)"
    [[ "$status" == "disabled" ]] || { echo "  ERROR: expected disabled, got '$status'"; return 1; }
}

# A unit genuinely absent from the listing must still report not_installed.
test_absent_unit_reports_not_installed() {
    local status
    status="$(PATH="$SANDBOX:$PATH" check_service_status definitely-not-a-real-unit)"
    [[ "$status" == "not_installed" ]] || { echo "  ERROR: expected not_installed, got '$status'"; return 1; }
}

# "eth1" must not be satisfied by "eth1Xservice" — the unescaped dot in the original
# pattern made `.` match any character.
test_unit_name_dot_is_literal() {
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
case "${1:-}" in
    list-unit-files)
        echo "UNIT FILE                                  STATE"
        echo "eth1Xservice                               enabled"
        ;;
esac
exit 0
STUB
    chmod +x "$SANDBOX/systemctl"

    local status
    status="$(PATH="$SANDBOX:$PATH" check_service_status eth1)"
    write_systemctl_stub
    [[ "$status" == "not_installed" ]] || {
        echo "  ERROR: 'eth1Xservice' wrongly matched unit 'eth1' (got '$status')"
        return 1
    }
}

# Primary path: `systemctl show` answers directly (no listing scan).
write_show_stub() {
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
if [[ "${1:-}" == "show" ]]; then
    printf 'LoadState=%s\nActiveState=%s\nUnitFileState=%s\n' "$STUB_LOAD" "$STUB_ACTIVE_STATE" "$STUB_FILE_STATE"
    exit 0
fi
echo "unexpected systemctl $*" >&2
exit 9
STUB
    chmod +x "$SANDBOX/systemctl"
}

test_show_path_states() {
    local got
    write_show_stub
    got="$(STUB_LOAD=loaded STUB_ACTIVE_STATE=active STUB_FILE_STATE=enabled PATH="$SANDBOX:$PATH" check_service_status eth1)"
    [[ "$got" == "running" ]] || { echo "  ERROR: active -> '$got'"; return 1; }
    got="$(STUB_LOAD=loaded STUB_ACTIVE_STATE=failed STUB_FILE_STATE=enabled PATH="$SANDBOX:$PATH" check_service_status eth1)"
    [[ "$got" == "stopped" ]] || { echo "  ERROR: failed+enabled -> '$got'"; return 1; }
    got="$(STUB_LOAD=loaded STUB_ACTIVE_STATE=inactive STUB_FILE_STATE=linked PATH="$SANDBOX:$PATH" check_service_status eth1)"
    [[ "$got" == "stopped" ]] || { echo "  ERROR: inactive+linked -> '$got'"; return 1; }
    got="$(STUB_LOAD=loaded STUB_ACTIVE_STATE=inactive STUB_FILE_STATE=disabled PATH="$SANDBOX:$PATH" check_service_status eth1)"
    [[ "$got" == "disabled" ]] || { echo "  ERROR: inactive+disabled -> '$got'"; return 1; }
    got="$(STUB_LOAD=not-found STUB_ACTIVE_STATE=inactive STUB_FILE_STATE='' PATH="$SANDBOX:$PATH" check_service_status eth1)"
    [[ "$got" == "not_installed" ]] || { echo "  ERROR: not-found -> '$got'"; return 1; }
    write_systemctl_stub
}

test_batch_statuses_single_call() {
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
if [[ "${1:-}" == "show" ]]; then
    echo "show $*" >> "$SHOW_LOG"
    printf 'Id=eth1.service\nLoadState=loaded\nActiveState=active\nUnitFileState=enabled\n\n'
    printf 'Id=cl.service\nLoadState=loaded\nActiveState=failed\nUnitFileState=enabled\n\n'
    printf 'Id=validator.service\nLoadState=loaded\nActiveState=inactive\nUnitFileState=static\n\n'
    printf 'Id=mev.service\nLoadState=loaded\nActiveState=inactive\nUnitFileState=disabled\n\n'
    printf 'Id=caddy.service\nLoadState=not-found\nActiveState=inactive\nUnitFileState=\n'
    exit 0
fi
exit 9
STUB
    chmod +x "$SANDBOX/systemctl"
    local log got calls expected
    log="$SANDBOX/show.log"
    : > "$log"
    got="$(SHOW_LOG="$log" PATH="$SANDBOX:$PATH" check_service_statuses eth1 cl validator mev caddy)"
    expected=$'eth1=running\ncl=stopped\nvalidator=stopped\nmev=disabled\ncaddy=not_installed'
    [[ "$got" == "$expected" ]] || { echo "  ERROR: got '$got'"; return 1; }
    calls=$(wc -l < "$log")
    [[ "$calls" -eq 1 ]] || { echo "  ERROR: expected one systemctl show call, got $calls"; return 1; }
    write_systemctl_stub
}

test_batch_statuses_falls_back_per_service() {
    local got
    got="$(PATH="$SANDBOX:$PATH" STUB_ACTIVE=1 STUB_ENABLED=1 check_service_statuses eth1 absent)"
    [[ "$got" == $'eth1=running\nabsent=not_installed' ]] || { echo "  ERROR: got '$got'"; return 1; }
    write_systemctl_stub
}

# service_exists() and is_systemd_unit_registered() used the same short-circuiting
# `systemctl list-unit-files | grep -q` pipeline, so they inherited the SIGPIPE race
# above (repair/update/teardown could skip an installed unit). Send a listing larger
# than the pipe buffer and match a unit on the first line.
write_large_listing_stub() {
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
case "${1:-}" in
    list-unit-files)
        echo "UNIT FILE                                  STATE"
        echo "eth1.service                               enabled"
        awk 'BEGIN { for (i = 0; i < 20000; i++) printf "filler-%05d.service                       enabled\n", i }'
        ;;
esac
STUB
    chmod +x "$SANDBOX/systemctl"
}

test_service_exists_survives_sigpipe() {
    local i
    write_large_listing_stub
    for i in $(seq 1 5); do
        PATH="$SANDBOX:$PATH" service_exists eth1
    done
    if PATH="$SANDBOX:$PATH" service_exists definitely-not-a-real-unit; then
        echo "  ERROR: absent unit reported as existing"
        return 1
    fi
    write_systemctl_stub
}

test_unit_registered_survives_sigpipe() {
    local i
    write_large_listing_stub
    for i in $(seq 1 5); do
        PATH="$SANDBOX:$PATH" is_systemd_unit_registered eth1
    done
    if PATH="$SANDBOX:$PATH" is_systemd_unit_registered definitely-not-a-real-unit; then
        echo "  ERROR: absent unit reported as registered"
        return 1
    fi
    write_systemctl_stub
}

test_service_exists_suffix_and_masked() {
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
if [[ "${1:-}" == "show" ]]; then
    case "$2" in
        eth1.service) echo loaded ;;
        masked.service) echo masked ;;
        *) echo not-found ;;
    esac
    exit 0
fi
exit 9
STUB
    chmod +x "$SANDBOX/systemctl"
    local name
    for name in eth1 eth1.service masked masked.service; do
        if ! PATH="$SANDBOX:$PATH" service_exists "$name"; then
            echo "  ERROR: $name reported absent"
            return 1
        fi
    done
    for name in absent absent.service; do
        if PATH="$SANDBOX:$PATH" service_exists "$name"; then
            echo "  ERROR: $name reported present"
            return 1
        fi
    done
    # Fallback path (show prints nothing): suffix must not double up
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
[[ "${1:-}" == "list-unit-files" ]] && { echo "eth1.service enabled"; exit 0; }
exit 0
STUB
    if ! PATH="$SANDBOX:$PATH" service_exists eth1.service; then
        echo "  ERROR: fallback rejected eth1.service"
        return 1
    fi
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
[[ "${1:-}" == "list-unit-files" ]] && { echo "eth1Xservice enabled"; exit 0; }
exit 0
STUB
    if PATH="$SANDBOX:$PATH" service_exists eth1; then
        echo "  ERROR: fallback treated '.' as a wildcard (eth1 matched eth1Xservice)"
        return 1
    fi
    write_systemctl_stub
}

test_service_exists_uses_targeted_show() {
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
if [[ "${1:-}" == "show" ]]; then
    printf '%s\n' "$STUB_LOAD_STATE"
    exit 0
fi
if [[ "${1:-}" == "list-unit-files" ]]; then
    echo "list-unit-files called" >> "$LIST_LOG"
    echo "eth1.service enabled"
    exit 0
fi
exit 9
STUB
    chmod +x "$SANDBOX/systemctl"
    local log="$SANDBOX/list.log"
    : > "$log"
    if ! PATH="$SANDBOX:$PATH" STUB_LOAD_STATE=loaded LIST_LOG="$log" service_exists eth1; then
        echo "  ERROR: loaded unit reported absent"
        return 1
    fi
    if PATH="$SANDBOX:$PATH" STUB_LOAD_STATE=not-found LIST_LOG="$log" service_exists eth1; then
        echo "  ERROR: not-found unit reported present"
        return 1
    fi
    if PATH="$SANDBOX:$PATH" STUB_LOAD_STATE=loaded LIST_LOG="$log" is_systemd_unit_registered eth1; then
        :
    else
        echo "  ERROR: loaded unit reported unregistered"
        return 1
    fi
    if PATH="$SANDBOX:$PATH" STUB_LOAD_STATE=not-found LIST_LOG="$log" is_systemd_unit_registered eth1; then
        echo "  ERROR: not-found unit reported registered"
        return 1
    fi
    if [[ -s "$log" ]]; then
        echo "  ERROR: targeted show path fell back to list-unit-files"
        return 1
    fi
    write_systemctl_stub
}

test_show_service_status_batches_units() {
    cat > "$SANDBOX/systemctl" <<'STUB'
#!/bin/bash
if [[ "${1:-}" == "show" ]]; then
    echo "show $*" >> "$SHOW_LOG"
    shift
    for unit in "$@"; do
        [[ "$unit" == -* ]] && continue
        [[ "$unit" == *.service ]] || unit="$unit.service"
        printf 'Id=%s\nLoadState=loaded\nActiveState=active\nUnitFileState=enabled\n\n' "$unit"
    done
    exit 0
fi
exit 9
STUB
    chmod +x "$SANDBOX/systemctl"
    local log="$SANDBOX/show.log" output calls
    : > "$log"
    output="$(SHOW_LOG="$log" PATH="$SANDBOX:$PATH" show_service_status)"
    calls=$(wc -l < "$log")
    if [[ "$calls" -ne 1 ]]; then
        echo "  ERROR: expected one batched show call, got $calls"
        return 1
    fi
    if ! grep -Fq "  - caddy: running" <<< "$output"; then
        echo "  ERROR: caddy status missing from summary"
        return 1
    fi
    write_systemctl_stub
}

echo "Running check_service_status regression tests..."
write_systemctl_stub

run_test "installed unit never intermittently reads as not_installed" test_installed_unit_is_stable
run_test "active unit reports running" test_running_unit_reports_running
run_test "inactive but enabled unit reports stopped" test_stopped_but_enabled_unit
run_test "inactive and disabled unit reports disabled" test_disabled_unit
run_test "absent unit reports not_installed" test_absent_unit_reports_not_installed
run_test "unit-name dot is matched literally" test_unit_name_dot_is_literal
run_test "systemctl show path maps states" test_show_path_states
run_test "batch statuses use one systemctl show call" test_batch_statuses_single_call
run_test "batch statuses fall back when show is empty" test_batch_statuses_falls_back_per_service
run_test "service_exists survives systemctl SIGPIPE" test_service_exists_survives_sigpipe
run_test "is_systemd_unit_registered survives systemctl SIGPIPE" test_unit_registered_survives_sigpipe
run_test "service_exists and unit registry use targeted show" test_service_exists_uses_targeted_show
run_test "service_exists handles .service suffix and masked units" test_service_exists_suffix_and_masked
run_test "show_service_status batches unit probes" test_show_service_status_batches_units

print_summary
