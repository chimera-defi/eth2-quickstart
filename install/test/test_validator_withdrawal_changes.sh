#!/bin/bash

set -Eeuo pipefail
# shellcheck disable=SC2317

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"
# shellcheck source=../../test/lib/test_utils.sh
source "$PROJECT_ROOT/test/lib/test_utils.sh"

setup_fake_env() {
    local temp_root
    temp_root="$(mktemp -d)"
    mkdir -p "$temp_root/bin"

    cp "$SCRIPT_DIR/fixtures/validator_withdrawal_changes_inventory.json" "$temp_root/validators.json"

    cat > "$temp_root/bin/deposit.sh" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
: "${MOCK_DEPOSIT_LOG:?missing MOCK_DEPOSIT_LOG}"
echo "[MOCK] deposit.sh $*" >> "$MOCK_DEPOSIT_LOG"
# The real deposit CLI prompts for the mnemonic on stdin when --mnemonic is
# omitted; capture it so the test can confirm it arrived off-argv.
if [[ -n "${MOCK_MNEMONIC_LOG:-}" ]]; then
    _stdin_mnemonic=""
    IFS= read -r _stdin_mnemonic || true
    printf '%s\n' "$_stdin_mnemonic" >> "$MOCK_MNEMONIC_LOG"
fi
out_dir=""
indices=""
exec_addr=""
for arg in "$@"; do
    case "$arg" in
        --bls_to_execution_changes_folder=*) out_dir="${arg#*=}" ;;
        --validator_indices=*) indices="${arg#*=}" ;;
        --execution_address=*) exec_addr="${arg#*=}" ;;
    esac
done
mkdir -p "$out_dir"
python3 - "$out_dir" "$indices" "$exec_addr" <<'PYEOF'
import json, os, sys
out_dir, indices, exec_addr = sys.argv[1:4]
idxs = [i for i in indices.split(',') if i]
# Mirror the real staking-deposit-cli: ONE timestamped file for ALL validators,
# not one file per index. Fixed epoch keeps the assertion deterministic.
# Include to_execution_address so the submit address check can verify it.
path = os.path.join(out_dir, 'bls_to_execution_change-1700000000.json')
records = [{'message': {'to_execution_address': exec_addr, 'validator_index': idx},
             'signature': '0xdeadbeef'} for idx in idxs]
with open(path, 'w') as fh:
    json.dump(records, fh)
    fh.write('\n')
PYEOF
EOF

    cat > "$temp_root/bin/curl" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
: "${MOCK_CURL_LOG:?missing MOCK_CURL_LOG}"
echo "[MOCK] curl $*" >> "$MOCK_CURL_LOG"
printf '200'
exit 0
EOF

    # Fake ip(8) that exits 0 with no default route — simulates an offline
    # machine, which is the correct operating environment for BLS signing.
    cat > "$temp_root/bin/ip" <<'EOF'
#!/bin/bash
exit 0
EOF
    chmod +x "$temp_root/bin/deposit.sh" "$temp_root/bin/curl" "$temp_root/bin/ip"

    cat > "$temp_root/mnemonic.txt" <<'EOF'
abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about
EOF
    chmod 600 "$temp_root/mnemonic.txt"
    cat > "$temp_root/password.txt" <<'EOF'
correct horse battery staple
EOF

    printf '%s\n' "$temp_root"
}

assert_contains() {
    local needle="$1"
    local file="$2"
    grep -qF -- "$needle" "$file"
}

assert_file_empty() {
    local file="$1"
    [[ ! -e "$file" || ! -s "$file" ]]
}

# shellcheck disable=SC2317
test_dry_run_reports_without_invoking_tools() {
    local temp_root output deposit_log curl_log
    temp_root="$(setup_fake_env)"
    deposit_log="$temp_root/deposit.log"
    curl_log="$temp_root/curl.log"

    output="$(PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh"         --validators-json "$temp_root/validators.json"         --credential-type 0x00         --dry-run         --generate         --submit         --yes         --withdrawal-address 0x1111111111111111111111111111111111111111         --mnemonic-file "$temp_root/mnemonic.txt"         --mnemonic-password-file "$temp_root/password.txt"         --out-dir "$temp_root/generated"         --deposit-tool deposit-sh         --beacon-url http://127.0.0.1:5052)"

    printf '%s
' "$output" | grep -q "Dry run: no files will be written or submitted."
    printf '%s
' "$output" | grep -q "Would affect 1 validator(s): 101"
    printf '%s
' "$output" | grep -q "generate-bls-to-execution-change"
    printf '%s
' "$output" | grep -q "bls_to_execution_change-101.json"
    assert_file_empty "$deposit_log"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_inventory_shows_withdrawal_types() {
    local temp_root output
    temp_root="$(setup_fake_env)"

    output="$(PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" --validators-json "$temp_root/validators.json" --credential-type all)"

    printf '%s\n' "$output" | grep -q "WCred"
    printf '%s\n' "$output" | grep -q "0x00"
    printf '%s\n' "$output" | grep -q "0x01"
    printf '%s\n' "$output" | grep -q "0x02"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_submit_requires_generation_manifest() {
    local temp_root output curl_log out_dir
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/stale"
    mkdir -p "$out_dir"
    printf '{"mock":true}\n' > "$out_dir/bls_to_execution_change-101.json"

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh"         --validators-json "$temp_root/validators.json"         --credential-type 0x00         --submit         --yes         --out-dir "$out_dir"         --deposit-tool deposit-sh         --beacon-url http://127.0.0.1:5052 2>&1)"
    local rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s
' "$output" | grep -q 'Missing generation manifest'
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_submit_only_accepts_manifest_withdrawal_address() {
    local temp_root output curl_log out_dir
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"101"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-101.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "0x00",
  "validator_indices": "101",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "withdrawal_address": "0x1111111111111111111111111111111111111111",
  "expected_files": ["bls_to_execution_change-101.json"]
}
JSONEOF

    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --submit \
        --yes \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052)"

    printf '%s\n' "$output" | grep -q "Submitting bls_to_execution_change-101.json"
    assert_contains "/eth/v1/beacon/pool/bls_to_execution_changes" "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_submit_aborts_without_manifest_address() {
    local temp_root curl_log out_dir rc=0
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"101"},"signature":"0xdeadbeef"},{"message":{"to_execution_address":"0x2222222222222222222222222222222222222222","validator_index":"102"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-101.json"
    printf '{"chain":"mainnet","selector":"0x00","validator_indices":"101,102","expected_files":["bls_to_execution_change-101.json"]}\n' > "$out_dir/.eth2qs-withdrawal-manifest"
    MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" --credential-type 0x00 --submit --yes \
        --out-dir "$out_dir" --deposit-tool deposit-sh --beacon-url http://127.0.0.1:5052 >/dev/null 2>&1 || rc=$?
    [[ $rc -ne 0 ]]
    [[ ! -s "$curl_log" ]]
    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_submit_rejects_record_missing_address_in_multi_record_file() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"101"},"signature":"0xdeadbeef"},{"message":{"validator_index":"101"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-101.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "0x00",
  "validator_indices": "101",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "withdrawal_address": "0x1111111111111111111111111111111111111111",
  "expected_files": ["bls_to_execution_change-101.json"]
}
JSONEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --submit \
        --yes \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "Cannot read to_execution_address"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_submit_rejects_file_address_mismatching_manifest() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"101"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-101.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "0x00",
  "validator_indices": "101",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "withdrawal_address": "0x2222222222222222222222222222222222222222",
  "expected_files": ["bls_to_execution_change-101.json"]
}
JSONEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --submit \
        --yes \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -qi "does not match manifest withdrawal_address"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_generate_and_submit_0x00_changes() {
    local temp_root output deposit_log curl_log out_dir mnemonic_log
    temp_root="$(setup_fake_env)"
    deposit_log="$temp_root/deposit.log"
    curl_log="$temp_root/curl.log"
    mnemonic_log="$temp_root/mnemonic.stdin.log"
    out_dir="$temp_root/generated"

    output="$(MOCK_DEPOSIT_LOG="$deposit_log" MOCK_CURL_LOG="$curl_log" MOCK_MNEMONIC_LOG="$mnemonic_log" PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --generate \
        --submit \
        --yes \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052)"

    assert_contains "0x00" "$deposit_log"
    assert_contains "generate-bls-to-execution-change" "$deposit_log"
    assert_contains "--validator_indices=101" "$deposit_log"
    assert_contains "--execution_address=0x1111111111111111111111111111111111111111" "$deposit_log"
    test -f "$out_dir/bls_to_execution_change-1700000000.json"
    assert_contains "/eth/v1/beacon/pool/bls_to_execution_changes" "$curl_log"

    # Security: the master mnemonic must NOT appear on argv (it would be visible
    # in /proc/<pid>/cmdline and `ps`). It must instead be delivered on stdin.
    if grep -q -- '--mnemonic=' "$deposit_log"; then return 1; fi
    assert_contains "abandon abandon abandon" "$mnemonic_log"

    printf '%s\n' "$output" | grep -q "Submitting bls_to_execution_change-1700000000.json"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_prompted_mnemonic_keeps_prompts_off_stdout() {
    local temp_root deposit_log mnemonic_log out_dir stdout_file stderr_file rc=0
    temp_root="$(setup_fake_env)"
    deposit_log="$temp_root/deposit.log"
    mnemonic_log="$temp_root/mnemonic.stdin.log"
    out_dir="$temp_root/generated"
    stdout_file="$temp_root/stdout.txt"
    stderr_file="$temp_root/stderr.txt"
    local phrase="abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"

    set +e
    printf '%s\n' "$phrase" | MOCK_DEPOSIT_LOG="$deposit_log" MOCK_MNEMONIC_LOG="$mnemonic_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --generate \
        --force-online \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 >"$stdout_file" 2>"$stderr_file"
    rc=$?
    set -e

    [[ $rc -eq 0 ]]
    grep -qF "Withdrawal mnemonic:" "$stderr_file"
    if grep -qF "Withdrawal mnemonic:" "$stdout_file"; then return 1; fi
    [[ "$(cat "$mnemonic_log")" == "$phrase" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_passphrase_file_refused() {
    local temp_root output
    temp_root="$(setup_fake_env)"

    set +e
    output="$(PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --generate \
        --yes \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --mnemonic-password-file "$temp_root/password.txt" \
        --out-dir "$temp_root/generated" \
        --deposit-tool deposit-sh 2>&1)"
    local rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "Mnemonic passphrases are not supported"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_prepare_rejects_bad_address_checksum() {
    local temp_root output deposit_log curl_log rc
    temp_root="$(setup_fake_env)"
    deposit_log="$temp_root/deposit.log"
    curl_log="$temp_root/curl.log"

    set +e
    output="$(MOCK_DEPOSIT_LOG="$deposit_log" MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-prepare \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --withdrawal-address 0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAeD \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --out-dir "$temp_root/generated" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --force-online 2>&1 < /dev/null)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "incorrect EIP-55 checksum"
    assert_file_empty "$deposit_log"
    assert_file_empty "$curl_log"
    [[ ! -e "$temp_root/generated/.eth2qs-withdrawal-manifest" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_prepare_requires_mnemonic() {
    local temp_root output deposit_log curl_log rc
    temp_root="$(setup_fake_env)"
    deposit_log="$temp_root/deposit.log"
    curl_log="$temp_root/curl.log"

    set +e
    output="$(MOCK_DEPOSIT_LOG="$deposit_log" MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-prepare \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --out-dir "$temp_root/generated" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --force-online 2>&1 < /dev/null)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "Withdrawal mnemonic is required."
    assert_file_empty "$deposit_log"
    assert_file_empty "$curl_log"
    [[ ! -e "$temp_root/generated/.eth2qs-withdrawal-manifest" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_prepare_warns_on_0x01_already() {
    local temp_root output deposit_log
    temp_root="$(setup_fake_env)"
    deposit_log="$temp_root/deposit.log"

    output="$(PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-prepare \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x01 \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --out-dir "$temp_root/generated" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --force-online --dry-run 2>&1)"

    printf '%s\n' "$output" | grep -q "may not require a withdrawal change"
    printf '%s\n' "$output" | grep -q "Would affect 1 validator(s): 102"
    printf '%s\n' "$output" | grep -q "bls_withdrawal_credentials_list=0x01"
    assert_file_empty "$deposit_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_rejects_unknown_index() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"999"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-999.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "0x00",
  "validator_indices": "999",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "withdrawal_address": "0x1111111111111111111111111111111111111111",
  "expected_files": ["bls_to_execution_change-999.json"]
}
JSONEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --yes 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "validator_indices mismatch"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_rejects_bad_file_address_checksum() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAeD","validator_index":"101"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-101.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "0x00",
  "validator_indices": "101",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "withdrawal_address": "0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed",
  "expected_files": ["bls_to_execution_change-101.json"]
}
JSONEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --yes 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "incorrect EIP-55 checksum"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
_write_multi_record_fixture() {
    local out_dir="$1" second_address="$2"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"101"},"signature":"0xdead"},{"message":{"to_execution_address":"%s","validator_index":"102"},"signature":"0xdead"},{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"103"},"signature":"0xdead"}]\n' \
        "$second_address" > "$out_dir/bls_to_execution_change-1700000000.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "all",
  "validator_indices": "101,102,103",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa,0x01bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb,0x02cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
  "withdrawal_address": "0x1111111111111111111111111111111111111111",
  "expected_files": ["bls_to_execution_change-1700000000.json"]
}
JSONEOF
}

# shellcheck disable=SC2317
test_change_submit_verifies_every_message_address() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    _write_multi_record_fixture "$out_dir" "0x2222222222222222222222222222222222222222"

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type all \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --yes 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "does not match"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_verifies_every_record_checksum() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    _write_multi_record_fixture "$out_dir" "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAeD"

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type all \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --yes 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "incorrect EIP-55 checksum"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_checks_every_address_spelling() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed","validator_index":"101"},"signature":"0xdead"},{"message":{"to_execution_address":"0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAeD","validator_index":"102"},"signature":"0xdead"},{"message":{"to_execution_address":"0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed","validator_index":"103"},"signature":"0xdead"}]
' > "$out_dir/bls_to_execution_change-1700000000.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "all",
  "validator_indices": "101,102,103",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa,0x01bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb,0x02cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
  "withdrawal_address": "0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed",
  "expected_files": ["bls_to_execution_change-1700000000.json"]
}
JSONEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type all \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --yes 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "incorrect EIP-55 checksum"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_rejects_closed_stdin() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"101"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-101.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "0x00",
  "validator_indices": "101",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "withdrawal_address": "0x1111111111111111111111111111111111111111",
  "expected_files": ["bls_to_execution_change-101.json"]
}
JSONEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 < /dev/null 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "stdin is closed"
    printf '%s\n' "$output" | grep -q "Re-run with --yes"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_declines_explicit_no() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"101"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-101.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "0x00",
  "validator_indices": "101",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "withdrawal_address": "0x1111111111111111111111111111111111111111",
  "expected_files": ["bls_to_execution_change-101.json"]
}
JSONEOF

    set +e
    output="$(printf 'n\n' | MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 2>&1)"
    rc=$?
    set -e

    [[ $rc -eq 0 ]]
    printf '%s\n' "$output" | grep -q "Submission aborted"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_checksum_falls_back_when_cast_fails() {
    local temp_root output
    temp_root="$(setup_fake_env)"

    cat > "$temp_root/bin/cast" <<'EOF'
#!/bin/bash
exit 2
EOF
    chmod +x "$temp_root/bin/cast"

    output="$(PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --dry-run \
        --generate \
        --yes \
        --withdrawal-address 0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --out-dir "$temp_root/generated" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052)"

    printf '%s\n' "$output" | grep -qF "EIP-55 verified): 0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
    printf '%s\n' "$output" | grep -q "Would affect 1 validator(s): 101"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_online_guard_refuses_networked_generate() {
    local temp_root output rc=0
    temp_root="$(setup_fake_env)"
    printf '#!/bin/bash\necho "default via 10.0.0.1 dev eth0"\n' > "$temp_root/bin/ip"
    chmod +x "$temp_root/bin/ip"

    set +e
    output="$(PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --generate \
        --dry-run \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --out-dir "$temp_root/generated" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "Refusing to generate signed BLS-to-execution messages on a networked machine."

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_force_online_bypasses_guard() {
    local temp_root output
    temp_root="$(setup_fake_env)"
    printf '#!/bin/bash\necho "default via 10.0.0.1 dev eth0"\n' > "$temp_root/bin/ip"
    chmod +x "$temp_root/bin/ip"

    output="$(PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --generate \
        --dry-run \
        --force-online \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --out-dir "$temp_root/generated" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052)"

    printf '%s\n' "$output" | grep -q "Dry run: no files will be written or submitted."

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_rejects_file_index_outside_manifest() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    mkdir -p "$out_dir"
    printf '[{"message":{"to_execution_address":"0x1111111111111111111111111111111111111111","validator_index":"999"},"signature":"0xdeadbeef"}]\n' > "$out_dir/bls_to_execution_change-101.json"
    cat > "$out_dir/.eth2qs-withdrawal-manifest" <<'JSONEOF'
{
  "chain": "mainnet",
  "selector": "0x00",
  "validator_indices": "101",
  "withdrawal_credentials": "0x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "withdrawal_address": "0x1111111111111111111111111111111111111111",
  "expected_files": ["bls_to_execution_change-101.json"]
}
JSONEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --yes 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "not in manifest selection"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_online_guard_fails_closed_when_ip_lookup_errors() {
    local temp_root output rc=0
    temp_root="$(setup_fake_env)"
    cat > "$temp_root/bin/ip" <<'EOF'
#!/bin/bash
echo "Cannot send dump request: Operation not permitted" >&2
exit 1
EOF
    chmod +x "$temp_root/bin/ip"

    set +e
    output="$(PATH="$temp_root/bin:$PATH" "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type 0x00 \
        --generate \
        --dry-run \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --out-dir "$temp_root/generated" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "Refusing to generate signed BLS-to-execution messages on a networked machine."

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_rejects_incomplete_manifest_coverage() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    _write_multi_record_fixture "$out_dir" "0x1111111111111111111111111111111111111111"
    # Drop validator 102 from the generated batch while leaving it in the manifest.
    python3 - "$out_dir/bls_to_execution_change-1700000000.json" <<'PYEOF'
import json, sys
path = sys.argv[1]
with open(path) as fh:
    records = json.load(fh)
records = [r for r in records if r["message"]["validator_index"] != "102"]
with open(path, "w") as fh:
    json.dump(records, fh)
PYEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type all \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --yes 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "validator_index 102 is missing"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_change_submit_rejects_duplicate_validator_index() {
    local temp_root output curl_log out_dir rc
    temp_root="$(setup_fake_env)"
    curl_log="$temp_root/curl.log"
    out_dir="$temp_root/generated"
    _write_multi_record_fixture "$out_dir" "0x1111111111111111111111111111111111111111"
    # Replace validator 102 with a duplicate 101 record.
    python3 - "$out_dir/bls_to_execution_change-1700000000.json" <<'PYEOF'
import json, sys
path = sys.argv[1]
with open(path) as fh:
    records = json.load(fh)
records[1]["message"]["validator_index"] = "101"
with open(path, "w") as fh:
    json.dump(records, fh)
PYEOF

    set +e
    output="$(MOCK_CURL_LOG="$curl_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/scripts/eth2qs.sh" credentials change-submit \
        --validators-json "$temp_root/validators.json" \
        --credential-type all \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 \
        --yes 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "Duplicate validator_index 101"
    assert_file_empty "$curl_log"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_generate_fails_on_partial_batch() {
    local temp_root output deposit_log out_dir rc
    temp_root="$(setup_fake_env)"
    deposit_log="$temp_root/deposit.log"
    out_dir="$temp_root/generated"

    cat > "$temp_root/bin/deposit.sh" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
out_dir=""
indices=""
exec_addr=""
for arg in "$@"; do
    case "$arg" in
        --bls_to_execution_changes_folder=*) out_dir="${arg#*=}" ;;
        --validator_indices=*) indices="${arg#*=}" ;;
        --execution_address=*) exec_addr="${arg#*=}" ;;
    esac
done
mkdir -p "$out_dir"
first="${indices%%,*}"
python3 - "$out_dir" "$first" "$exec_addr" <<'PYEOF'
import json, os, sys
out_dir, idx, exec_addr = sys.argv[1:4]
path = os.path.join(out_dir, 'bls_to_execution_change-1700000000.json')
with open(path, 'w') as fh:
    json.dump([{'message': {'to_execution_address': exec_addr, 'validator_index': idx},
                'signature': '0xdeadbeef'}], fh)
    fh.write('\n')
PYEOF
EOF
    chmod +x "$temp_root/bin/deposit.sh"

    set +e
    output="$(MOCK_DEPOSIT_LOG="$deposit_log" PATH="$temp_root/bin:$PATH" \
        "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$temp_root/validators.json" \
        --credential-type all \
        --generate \
        --withdrawal-address 0x1111111111111111111111111111111111111111 \
        --mnemonic-file "$temp_root/mnemonic.txt" \
        --out-dir "$out_dir" \
        --deposit-tool deposit-sh \
        --beacon-url http://127.0.0.1:5052 2>&1)"
    rc=$?
    set -e

    [[ $rc -ne 0 ]]
    printf '%s\n' "$output" | grep -q "validator_index 102 is missing"
    [[ ! -e "$out_dir/.eth2qs-withdrawal-manifest" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_withdrawal_helper_shellcheck_clean() {
    command -v shellcheck >/dev/null 2>&1 || { echo "shellcheck not installed; skipping"; return 0; }
    run_shellcheck "$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh"
}

echo "=========================================="
echo "Validator Withdrawal Change Test Suite"
echo "=========================================="

run_test "dry run reports without invoking tools" test_dry_run_reports_without_invoking_tools
run_test "inventory shows withdrawal types" test_inventory_shows_withdrawal_types
run_test "submit requires generation manifest" test_submit_requires_generation_manifest
run_test "submit only accepts manifest withdrawal address" test_submit_only_accepts_manifest_withdrawal_address
run_test "submit aborts without manifest address" test_submit_aborts_without_manifest_address
run_test "submit rejects record missing address in multi-record file" test_submit_rejects_record_missing_address_in_multi_record_file
run_test "submit rejects file address mismatching manifest" test_submit_rejects_file_address_mismatching_manifest
run_test "generate and submit 0x00 changes" test_generate_and_submit_0x00_changes
run_test "prompted mnemonic keeps prompts off stdout" test_prompted_mnemonic_keeps_prompts_off_stdout
run_test "passphrase file refused for non-dry-run generate" test_passphrase_file_refused
run_test "change-prepare rejects bad address checksum" test_change_prepare_rejects_bad_address_checksum
run_test "change-prepare requires mnemonic" test_change_prepare_requires_mnemonic
run_test "change-prepare warns on 0x01 already" test_change_prepare_warns_on_0x01_already
run_test "change-submit rejects unknown validator index" test_change_submit_rejects_unknown_index
run_test "change-submit rejects file index outside manifest" test_change_submit_rejects_file_index_outside_manifest
run_test "change-submit rejects incomplete manifest coverage" test_change_submit_rejects_incomplete_manifest_coverage
run_test "change-submit rejects duplicate validator index" test_change_submit_rejects_duplicate_validator_index
run_test "change-submit rejects bad file address checksum" test_change_submit_rejects_bad_file_address_checksum
run_test "change-submit verifies every message address" test_change_submit_verifies_every_message_address
run_test "change-submit verifies every record checksum" test_change_submit_verifies_every_record_checksum
run_test "change-submit checks every address spelling" test_change_submit_checks_every_address_spelling
run_test "change-submit rejects closed stdin" test_change_submit_rejects_closed_stdin
run_test "change-submit declines explicit no" test_change_submit_declines_explicit_no
run_test "checksum falls back when cast fails" test_checksum_falls_back_when_cast_fails
run_test "online guard refuses networked generate" test_online_guard_refuses_networked_generate
run_test "generate fails on partial batch" test_generate_fails_on_partial_batch
run_test "online guard fails closed when ip lookup errors" test_online_guard_fails_closed_when_ip_lookup_errors
run_test "--force-online bypasses online guard" test_force_online_bypasses_guard
run_test "withdrawal helper is shellcheck clean" test_withdrawal_helper_shellcheck_clean

print_summary
