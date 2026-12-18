#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

# shellcheck source=../../lib/install_planner.sh
source "$PROJECT_ROOT/lib/install_planner.sh"

assert_plan() {
    local chain="$1"
    local is_root="$2"
    local operator_exists="$3"
    local installed_count="$4"
    local expected_count="$5"
    local expected_state="$6"
    local expected_action="$7"

    planner_determine_next_action "$chain" "$is_root" "$operator_exists" "$installed_count" "$expected_count"
    [[ "$PLAN_STATE" == "$expected_state" ]] && [[ "$PLAN_NEXT_ACTION" == "$expected_action" ]]
}

test_needs_phase1() {
    assert_plan "ethereum" "true" "false" 0 2 "needs_phase1" "phase1"
}

test_needs_relogin() {
    assert_plan "ethereum" "true" "true" 0 2 "needs_relogin" "relogin"
}

test_needs_phase2() {
    assert_plan "ethereum" "false" "true" 0 2 "needs_phase2" "phase2"
}

test_needs_monad_install() {
    assert_plan "monad" "false" "true" 0 3 "needs_monad_install" "monad_install"
}

test_installed_state() {
    assert_plan "ethereum" "false" "true" 2 2 "installed" "noop"
}

test_partial_review_state() {
    assert_plan "ethereum" "false" "true" 1 2 "partial_install_review" "review"
}

# Unlike the pure planner assertions above, this drives the real ensure.sh. That made it
# depend on the host: ensure.sh derives its plan from the services actually installed
# here, and the --confirm guard only applies to phase1/phase2/monad_install. On a machine
# already running a node the plan is "noop" or "review", neither of which is guarded, so
# the assertion was wrong through no fault of ensure.sh. Stub systemd out so the planner
# always sees a bare host and the guarded phase2 path is what gets exercised.
test_ensure_requires_confirm() {
    local sandbox output
    sandbox="$(mktemp -d)"
    # shellcheck disable=SC2064  # expand sandbox now, not at trap time
    trap "rm -rf '$sandbox'" RETURN

    cat > "$sandbox/systemctl" <<'STUB'
#!/bin/bash
# A bare host: no units installed, so the planner resolves to a phase install.
case "${1:-}" in
    list-unit-files) echo "UNIT FILE                                  STATE" ;;
    is-active|is-enabled) exit 3 ;;
esac
exit 0
STUB
    chmod +x "$sandbox/systemctl"

    if output="$(PATH="$sandbox:$PATH" "$PROJECT_ROOT/install/utils/ensure.sh" --apply 2>&1)"; then
        echo "  ERROR: ensure --apply should require --confirm"
        return 1
    fi

    if grep -q -- "--confirm" <<< "$output"; then
        return 0
    fi

    echo "  ERROR: missing --confirm guidance in ensure output"
    return 1
}

test_collect_service_states_batches_when_available() {
    (
        check_service_statuses() { printf 'eth1=running\ncl=disabled\n'; }
        check_service_status() { echo "fallback-called" >&2; return 1; }
        planner_collect_service_states ethereum
        [[ "${PLAN_SERVICE_STATUSES[*]}" == "running disabled" ]]
    )
}

echo "=========================================="
echo "Install Planner Test Suite"
echo "=========================================="

run_test "ethereum root without operator -> phase1" test_needs_phase1
run_test "ethereum root with operator -> relogin" test_needs_relogin
run_test "ethereum non-root -> phase2" test_needs_phase2
run_test "monad non-root -> monad_install" test_needs_monad_install
run_test "fully installed stack -> noop" test_installed_state
run_test "partial install -> review" test_partial_review_state
run_test "ensure apply requires confirm" test_ensure_requires_confirm
run_test "planner collects service states in one batch when available" test_collect_service_states_batches_when_available

print_summary
