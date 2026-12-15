#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

source "$PROJECT_ROOT/install/test/lib/test_harness.sh"

test_eth2qs_help_and_unknown_command() {
    local output rc=0
    output="$("$PROJECT_ROOT/scripts/eth2qs.sh" help)"
    [[ "$output" == *"Usage: ./scripts/eth2qs.sh"* ]]
    "$PROJECT_ROOT/scripts/eth2qs.sh" >/dev/null
    output="$("$PROJECT_ROOT/scripts/eth2qs.sh" no-such-command 2>&1)" || rc=$?
    [[ "$rc" == "1" ]]
    [[ "$output" == *"Unknown command"* ]]
}

test_install_sh_rejects_unknown_option() {
    local output rc=0
    output="$(bash "$PROJECT_ROOT/install.sh" --definitely-unknown 2>&1)" || rc=$?
    [[ "$rc" == "2" ]]
    [[ "$output" == *"Unknown option"* ]]
    bash "$PROJECT_ROOT/install.sh" --help >/dev/null
}

test_plan_and_ensure_require_chain_value() {
    local output rc
    for script in install/utils/plan.sh install/utils/ensure.sh; do
        rc=0
        output="$("$PROJECT_ROOT/$script" --chain 2>&1)" || rc=$?
        [[ "$rc" == "2" ]]
        [[ "$output" == *"--chain requires a value"* ]]
        rc=0
        output="$("$PROJECT_ROOT/$script" --chain "" 2>&1)" || rc=$?
        [[ "$rc" == "2" ]]
        [[ "$output" == *"--chain requires a value"* ]]
        rc=0
        output="$("$PROJECT_ROOT/$script" --chain --json 2>&1)" || rc=$?
        [[ "$rc" == "2" ]]
        [[ "$output" == *"--chain requires a value"* ]]
    done
}

test_debug_rejects_invalid_line_counts() {
    local output rc
    for value in 0 -1 10001; do
        rc=0
        output="$("$PROJECT_ROOT/install/utils/debug.sh" --lines "$value" --json 2>&1)" || rc=$?
        [[ "$rc" == "2" ]]
        [[ "$output" == *"--lines must be between"* ]]
    done
}

run_test "eth2qs help and unknown command exit codes" test_eth2qs_help_and_unknown_command
run_test "install.sh rejects unknown options" test_install_sh_rejects_unknown_option
run_test "plan and ensure require --chain values" test_plan_and_ensure_require_chain_value
run_test "debug rejects non-positive and huge --lines" test_debug_rejects_invalid_line_counts

print_summary
