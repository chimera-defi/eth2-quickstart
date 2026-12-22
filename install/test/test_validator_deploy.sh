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
test_lodestar_import_uses_repo_keystore_flags() {
    local temp_root output
    temp_root="$(mktemp -d)"

    output="$(HOME="$temp_root" bash -c 'source "$1"; import_keys_to_client lodestar "$2"' _ "$PROJECT_ROOT/install/utils/validator_deploy.sh" "$temp_root/keys")"

    [[ "$output" == *"lodestar validator import --keystoresDir $temp_root/keys"* ]]
    [[ "$output" == *"--secretsDir $temp_root/.local/share/lodestar/validators/secrets"* ]]
    [[ "$output" != *"--importKeystores"* ]]
    [[ "$output" != *"--dataDir"* ]]

    rm -rf "$temp_root"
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
run_test "lodestar import uses keystoresDir and secretsDir" test_lodestar_import_uses_repo_keystore_flags
run_test "import commands quote paths with spaces" test_import_commands_quote_paths_with_spaces

print_summary
