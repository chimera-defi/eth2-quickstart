#!/bin/bash

set -Eeuo pipefail
# shellcheck disable=SC2317

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

test_yes_skips_prompt() {
    local temp_root temp_manage temp_list output
    temp_root="$(mktemp -d)"
    temp_manage="$temp_root/validator_manage.sh"
    temp_list="$temp_root/validator_list.sh"

    cat > "$temp_manage" <<'EOF'
#!/bin/bash
echo "MANAGE:$*"
EOF
    chmod +x "$temp_manage"

    cat > "$temp_list" <<'EOF'
#!/bin/bash
echo "LIST:$*"
EOF
    chmod +x "$temp_list"

    output="$(bash -c '
        source "$1"
        SCRIPT_DIR="$2"
        ROOT_DIR="$3"
        main --yes
    ' _ "$PROJECT_ROOT/install/utils/validator_exit.sh" "$temp_root" "$PROJECT_ROOT")"

    rm -rf "$temp_root"
    [[ "$output" == *"MANAGE:--exit"* ]]
    [[ "$output" != *"Proceed to the interactive exit flow"* ]]
}

echo "=========================================="
echo "Validator Exit Test Suite"
echo "=========================================="

run_test "--yes skips prompt and execs exit flow" test_yes_skips_prompt

print_summary
