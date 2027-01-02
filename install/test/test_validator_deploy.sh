#!/bin/bash

set -Eeuo pipefail
# shellcheck disable=SC2317

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

# shellcheck disable=SC2317
test_prysm_keystore_dir_uses_wallet_dir() {
    local temp_root output
    temp_root="$(mktemp -d)"

    output="$(HOME="$temp_root" bash -c 'source "$1"; get_client_keystore_dir prysm' _ "$PROJECT_ROOT/install/utils/validator_deploy.sh")"
    rm -rf "$temp_root"

    [[ "$output" == "$temp_root/.eth2validators/prysm-wallet-v2" ]]
}

# shellcheck disable=SC2317
test_prysm_import_uses_wallet_and_password_files() {
    local temp_root output
    temp_root="$(mktemp -d)"

    output="$(HOME="$temp_root" bash -c 'source "$1"; import_keys_to_client prysm "$2"' _ "$PROJECT_ROOT/install/utils/validator_deploy.sh" "$temp_root/keys")"

    [[ "$output" == *"--keys-dir=$temp_root/keys"* ]]
    [[ "$output" == *"--wallet-dir=$temp_root/.eth2validators/prysm-wallet-v2"* ]]
    [[ "$output" == *"--wallet-password-file=$temp_root/secrets/pass.txt"* ]]
    [[ "$output" == *"--accept-terms-of-use"* ]]
    [[ "$output" != *"--mainnet"* ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_lodestar_import_uses_import_keystores_flag() {
    local temp_root output
    temp_root="$(mktemp -d)"

    output="$(HOME="$temp_root" bash -c 'source "$1"; import_keys_to_client lodestar "$2"' _ "$PROJECT_ROOT/install/utils/validator_deploy.sh" "$temp_root/keys")"

    [[ "$output" == *"$temp_root/lodestar/lodestar validator import"* ]]
    [[ "$output" == *"--importKeystores $temp_root/keys"* ]]
    [[ "$output" == *"--dataDir $temp_root/.local/share/lodestar/validator"* ]]
    [[ "$output" != *"--keystoresDir $temp_root/keys"* ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_generate_keys_keystore_password_not_on_argv() {
    local src="$PROJECT_ROOT/install/utils/validator_deploy.sh"
    local needle="--keystore_password \"\$keystore_password\""
    if grep -Fq -- "$needle" "$src"; then
        echo "validator_deploy.sh still passes the keystore password via --keystore_password"
        return 1
    fi
    if grep -Fq '        --keystore_password' "$src"; then
        echo "validator_deploy.sh still adds --keystore_password to the deposit CLI argv"
        return 1
    fi
    echo "validator_deploy.sh keeps the keystore password out of the deposit CLI argv"
}

# shellcheck disable=SC2317
test_import_commands_quote_paths_with_spaces() {
    local temp_root space_dir output
    temp_root="$(mktemp -d)"
    space_dir="$temp_root/keys with space"

    output="$(HOME="$temp_root" bash -c 'source "$1"; import_keys_to_client lighthouse "$2"' _ "$PROJECT_ROOT/install/utils/validator_deploy.sh" "$space_dir")"

    [[ "$output" == *"$temp_root/keys\\ with\\ space"* ]]

    rm -rf "$temp_root"
}

echo "=========================================="
echo "Validator Deploy Test Suite"
echo "=========================================="

run_test "prysm keystore dir uses wallet dir" test_prysm_keystore_dir_uses_wallet_dir
run_test "prysm import includes wallet dir and password file" test_prysm_import_uses_wallet_and_password_files
run_test "lodestar import uses importKeystores and validator dataDir" test_lodestar_import_uses_import_keystores_flag
run_test "import commands quote paths with spaces" test_import_commands_quote_paths_with_spaces
run_test "generate_keys keeps the keystore password off the deposit CLI argv" test_generate_keys_keystore_password_not_on_argv

print_summary
