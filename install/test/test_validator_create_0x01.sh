#!/bin/bash

set -Eeuo pipefail
# shellcheck disable=SC2317

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

setup_fake_env() {
    local temp_root
    temp_root="$(mktemp -d)"
    mkdir -p "$temp_root/bin"

    cat > "$temp_root/bin/deposit.sh" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
if [[ "${*: -1}" == "--help" ]]; then
    echo "--compounding / --regular_withdrawal"
    exit 0
fi
: "${MOCK_DEPOSIT_LOG:?missing MOCK_DEPOSIT_LOG}"
echo "[MOCK] deposit.sh $*" >> "$MOCK_DEPOSIT_LOG"
EOF
    chmod +x "$temp_root/bin/deposit.sh"

    cat > "$temp_root/validator_list.sh" <<'EOF'
#!/bin/bash
echo "LIST:$*"
EOF
    chmod +x "$temp_root/validator_list.sh"

    printf '%s
' "$temp_root"
}

# shellcheck disable=SC2317
test_preview_mentions_standard_credentials() {
    local temp_root output
    temp_root="$(setup_fake_env)"

    output="$(bash -c '
        source "$1"
        SCRIPT_DIR="$2"
        ROOT_DIR="$3"
        set --
        main
    ' _ "$PROJECT_ROOT/install/utils/validator_create_0x01.sh" "$temp_root" "$PROJECT_ROOT")"

    printf '%s
' "$output" | grep -q "0x01 Validator Entry Checklist"
    printf '%s
' "$output" | grep -q "standard / 0x01"
    printf '%s\n' "$output" | grep -q "new-mnemonic --regular_withdrawal --num_validators=1"
    printf '%s
' "$output" | grep -q "LIST:"
    if printf '%s
' "$output" | grep -q -- "--compounding"; then
        return 1
    fi

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_launch_uses_deposit_without_compounding() {
    local temp_root output deposit_log
    temp_root="$(setup_fake_env)"
    deposit_log="$temp_root/deposit.log"

    output="$(MOCK_DEPOSIT_LOG="$deposit_log" PATH="$temp_root/bin:$PATH" bash -c '
        source "$1"
        SCRIPT_DIR="$2"
        ROOT_DIR="$3"
        set --
        main --launch
    ' _ "$PROJECT_ROOT/install/utils/validator_create_0x01.sh" "$temp_root" "$PROJECT_ROOT")"

    printf '%s
' "$output" | grep -q "Launching local deposit CLI"
    grep -F -q "[MOCK] deposit.sh new-mnemonic" "$deposit_log"
    if grep -q -- "--compounding" "$deposit_log"; then
        return 1
    fi

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_launch_secures_generated_key_permissions() {
    local temp_root output
    temp_root="$(setup_fake_env)"

    cat > "$temp_root/bin/deposit.sh" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
if [[ "${*: -1}" == "--help" ]]; then
    echo "--compounding / --regular_withdrawal"
    exit 0
fi
folder=""
for arg in "$@"; do
    case "$arg" in
        --folder=*) folder="${arg#--folder=}" ;;
    esac
done
mkdir -p "$folder/sub"
printf 'keystore\n' > "$folder/keystore-1.json"
printf 'password\n' > "$folder/sub/password.txt"
EOF
    chmod +x "$temp_root/bin/deposit.sh"

    output="$(PATH="$temp_root/bin:$PATH" bash -c '
        source "$1"
        SCRIPT_DIR="$2"
        ROOT_DIR="$3"
        main --launch --folder "$4"
    ' _ "$PROJECT_ROOT/install/utils/validator_create_0x01.sh" "$temp_root" "$PROJECT_ROOT" "$temp_root/keys" 2>&1)"

    printf '%s\n' "$output" | grep -q "Launching local deposit CLI"
    [[ "$(stat -c %a "$temp_root/keys")" == "700" ]]
    [[ "$(stat -c %a "$temp_root/keys/keystore-1.json")" == "600" ]]
    [[ "$(stat -c %a "$temp_root/keys/sub")" == "700" ]]
    [[ "$(stat -c %a "$temp_root/keys/sub/password.txt")" == "600" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
check_launch_refuses_symlinked_folder() {
    local suffix="$1" temp_root output
    temp_root="$(setup_fake_env)"
    mkdir -p "$temp_root/real-keys"
    ln -s "$temp_root/real-keys" "$temp_root/link-keys"

    output="$(PATH="$temp_root/bin:$PATH" bash -c '
        source "$1"
        SCRIPT_DIR="$2"
        ROOT_DIR="$3"
        main --launch --folder "$4"
    ' _ "$PROJECT_ROOT/install/utils/validator_create_0x01.sh" "$temp_root" "$PROJECT_ROOT" "$temp_root/link-keys$suffix" 2>&1 || true)"

    printf '%s\n' "$output" | grep -q "Refusing to write validator keys through a symlinked folder" || return 1
    if printf '%s\n' "$output" | grep -q "Launching local deposit CLI"; then
        return 1
    fi

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_launch_refuses_symlinked_folder_with_trailing_slash() {
    check_launch_refuses_symlinked_folder "/"
}

# shellcheck disable=SC2317
test_launch_refuses_symlinked_folder_with_trailing_dot() {
    check_launch_refuses_symlinked_folder "/." && check_launch_refuses_symlinked_folder "/.//./"
}

# Launch with a CLI whose --help shows $1; the launch line ends up in $LAUNCH_LINE.
launch_with_help() {
    local temp_root
    temp_root="$(setup_fake_env)"
    cat > "$temp_root/bin/deposit.sh" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
if [[ "${*: -1}" == "--help" ]]; then
    printf '%s\n' "$MOCK_HELP"
    exit 0
fi
echo "$*" >> "$MOCK_DEPOSIT_LOG"
EOF
    chmod +x "$temp_root/bin/deposit.sh"

    MOCK_HELP="$1" MOCK_DEPOSIT_LOG="$temp_root/deposit.log" PATH="$temp_root/bin:$PATH" bash -c '
        source "$1"
        SCRIPT_DIR="$2"
        ROOT_DIR="$3"
        main --launch --tool deposit-sh --folder "$4"
    ' _ "$PROJECT_ROOT/install/utils/validator_create_0x01.sh" "$temp_root" "$PROJECT_ROOT" "$temp_root/keys" >/dev/null 2>&1 &&
        LAUNCH_RC=0 || LAUNCH_RC=$?
    LAUNCH_LINE="$(cat "$temp_root/deposit.log" 2>/dev/null || true)"
    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_launch_asks_for_regular_withdrawal() {
    # ethstaker 1.4.0, then 1.3.0
    launch_with_help "--compounding / --regular_withdrawal"
    [[ " $LAUNCH_LINE " == *" --regular_withdrawal "* ]] || return 1
    launch_with_help "--compounding / --regular-withdrawal"
    [[ " $LAUNCH_LINE " == *" --regular-withdrawal "* ]] || return 1
    # a CLI without compounding rejects either flag
    launch_with_help "--num_validators INTEGER"
    [[ "$LAUNCH_LINE" != *regular* ]] || return 1
}

# shellcheck disable=SC2317
test_launch_stops_when_help_cannot_be_read() {
    launch_with_help ""
    [[ $LAUNCH_RC -ne 0 && -z "$LAUNCH_LINE" ]]
}

echo "=========================================="
echo "Validator 0x01 Creation Test Suite"
echo "=========================================="

run_test "preview mentions standard credentials" test_preview_mentions_standard_credentials
run_test "launch uses deposit without compounding" test_launch_uses_deposit_without_compounding
run_test "launch asks the CLI for regular (0x01) withdrawal" test_launch_asks_for_regular_withdrawal
run_test "launch stops when the CLI's options cannot be read" test_launch_stops_when_help_cannot_be_read
run_test "launch secures generated key permissions" test_launch_secures_generated_key_permissions
run_test "launch refuses symlinked folder with trailing slash" test_launch_refuses_symlinked_folder_with_trailing_slash
run_test "launch refuses symlinked folder with trailing dot" test_launch_refuses_symlinked_folder_with_trailing_dot

print_summary
