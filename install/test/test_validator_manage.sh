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
    cp "$SCRIPT_DIR/fixtures/validator_withdrawal_changes_inventory.json" "$temp_root/validators.json"
    printf '%s\n' "$temp_root"
}

# EIP-7251 consolidation requires 0x01 withdrawal credentials on both
# validators; the shared fixture mixes 0x00/0x01/0x02. This writes a copy with
# every validator patched to 0x01 for positive-path consolidation tests.
write_all_0x01_fixture() {
    python3 - "$1" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for v in d.get('validators', []):
    v.setdefault('validator', {})['withdrawal_credentials'] = ('0x02' if v.get('index') == '102' else '0x01') + '00' * 11 + 'ab' * 20
json.dump(d, open(sys.argv[2], 'w'))
PY
}

test_resolve_selection_to_pubkeys() {
    local temp_root output
    temp_root="$(setup_fake_env)"

    output="$(bash -c 'source "$1"; resolve_selection_to_pubkeys "$2" "101 102"' _ "$PROJECT_ROOT/install/utils/validator_manage.sh" "$temp_root/validators.json")"
    [[ "$output" == "0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff00001111,0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff000011112222" ]]

    output="$(bash -c 'source "$1"; resolve_selection_to_pubkeys "$2" all' _ "$PROJECT_ROOT/install/utils/validator_manage.sh" "$temp_root/validators.json")"
    [[ "$output" == "0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff00001111,0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff000011112222,0xccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff0000111122223333" ]]

    rm -rf "$temp_root"
}

test_resolve_consolidation_contract_guard() {
    local output
    output="$(bash -c 'source "$1"; CONSOLIDATION_CONTRACT=""; CONSOLIDATION_CHAIN=holesky; resolve_consolidation_contract' _ "$PROJECT_ROOT/install/utils/validator_manage.sh" 2>&1)" && return 1
    [[ "$output" == *"No consolidation contract is configured for chain 'holesky'"* ]]
}

test_consolidation_rejects_32_byte_pubkeys() {
    local temp_root source_pubkey target_pubkey output
    temp_root="$(setup_fake_env)"
    source_pubkey="0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999"
    target_pubkey="0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaa"

    output="$(bash -c 'source "$1"; validate_consolidation_selection "$2" "$3" "$4"' _ "$PROJECT_ROOT/install/utils/validator_manage.sh" "$temp_root/validators.json" "$source_pubkey" "$target_pubkey" 2>&1)" && return 1
    [[ "$output" == *"Invalid source pubkey format"* ]]
    [[ "$output" == *"Invalid target pubkey format"* ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_cmd_consolidate_rejects_non_inventory_or_duplicate_pubkeys() {
    local temp_root temp_bin cast_log fixture source_pubkey target_pubkey priv_key runner output
    temp_root="$(mktemp -d)"
    temp_bin="$temp_root/bin"
    mkdir -p "$temp_bin"
    cast_log="$temp_root/cast.log"
    fixture="$PROJECT_ROOT/install/test/fixtures/validator_withdrawal_changes_inventory.json"
    source_pubkey="0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff000011112222"
    target_pubkey="0xdddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
    priv_key="0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"
    runner="$temp_root/run.sh"

    cat > "$temp_bin/cast" <<'EOF'
#!/bin/bash
set -euo pipefail
log_file="${CAST_LOG_FILE:?}"
echo "$*" >> "$log_file"
exit 1
EOF
    chmod +x "$temp_bin/cast"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_manage.sh"
load_local_validators() { cp "$fixture" "\$1"; }
print_local_validators() { :; }
confirm_destructive() { return 0; }
query_execution_chain_id_hex() { echo 0x1; }
consolidation_source_ready() { :; }  # covered in test_consolidation_consolidate.sh
curl() {
    if [[ "\$*" == *eth_call* ]]; then
        echo '{"jsonrpc":"2.0","id":1,"result":"0x1"}'
        return 0
    fi
    command curl "\$@"
}
cmd_consolidate
EOF
    chmod +x "$runner"

    output="$(printf '%s\n%s\n%s\n' "$source_pubkey" "$target_pubkey" "$priv_key" | PATH="$temp_bin:$PATH" CAST_LOG_FILE="$cast_log" bash "$runner" 2>&1 || true)"

    printf '%s\n' "$output" | grep -q 'Target pubkey not found in local inventory:'
    [[ ! -e "$cast_log" || ! -s "$cast_log" ]]

    rm -rf "$temp_root"
}

test_cmd_consolidate_uses_temp_keystore() {
    local temp_root temp_bin cast_log fixture source_pubkey target_pubkey priv_key runner output
    temp_root="$(mktemp -d)"
    temp_bin="$temp_root/bin"
    mkdir -p "$temp_bin"
    cast_log="$temp_root/cast.log"
    fixture="$PROJECT_ROOT/install/test/fixtures/validator_withdrawal_changes_inventory.json"
    ok_fixture="$temp_root/validators_ok.json"
    write_all_0x01_fixture "$fixture" "$ok_fixture"
    source_pubkey="0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff00001111"
    target_pubkey="0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff000011112222"
    priv_key="0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"
    runner="$temp_root/run.sh"

    cat > "$temp_bin/cast" <<'EOF'
#!/bin/bash
set -euo pipefail
log_file="${CAST_LOG_FILE:?}"
case "$1" in
    wallet)
        shift
        if [[ "$1" == "address" ]]; then
            echo "0xABABABABABABABABABABABABABABABABABABABAB"
            exit 0
        fi
        if [[ "$1" != "import" ]]; then
            echo "unsupported cast wallet command: $*" >&2
            exit 1
        fi
        shift
        keystore_dir=""
        account_name=""
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --keystore-dir)
                    keystore_dir="$2"
                    shift 2
                    ;;
                --interactive)
                    shift
                    ;;
                *)
                    account_name="$1"
                    shift
                    ;;
            esac
        done
        mkdir -p "$keystore_dir"
        printf 'Enter private key:'
        IFS= read -r _imported_key
        printf 'Enter password: '
        IFS= read -r _imported_password
        : > "$keystore_dir/${account_name}"
        ;;
    send)
        printf '%s
' "$*" >> "$log_file"
        cat >/dev/null || true
        echo "0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"
        ;;
    receipt)
        echo '{"status":"0x1"}'
        ;;
    *)
        echo "unsupported cast command: $*" >&2
        exit 1
        ;;
esac
EOF
    chmod +x "$temp_bin/cast"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_manage.sh"
load_local_validators() { cp "$ok_fixture" "\$1"; }
print_local_validators() { :; }
confirm_destructive() { return 0; }
query_execution_chain_id_hex() { echo 0x1; }
consolidation_source_ready() { :; }  # covered in test_consolidation_consolidate.sh
curl() {
    if [[ "\$*" == *eth_call* ]]; then
        echo '{"jsonrpc":"2.0","id":1,"result":"0x1"}'
        return 0
    fi
    command curl "\$@"
}
cmd_consolidate
EOF
    chmod +x "$runner"

    output="$(printf '%s
%s
%s
' "$source_pubkey" "$target_pubkey" "$priv_key" | PATH="$temp_bin:$PATH" CAST_LOG_FILE="$cast_log" bash -x "$runner" 2>&1)"

    local send_line
    send_line="$(cat "$cast_log")"
    [[ "$send_line" == *"send 0x0000BBdDc7CE488642fb579F8B00f3a590007251"* ]]
    [[ "$send_line" == *"--keystore "* ]]
    [[ "$send_line" == *"--password-file "* ]]
    [[ "$send_line" != *"--private-key"* ]]
    # No grep -q pipeline here: under pipefail its SIGPIPE would hide a leak.
    if [[ "$(grep -E '^\+' <<< "$output")" == *"$priv_key"* ]]; then
        echo "bash -x trace leaked the private key"
        return 1
    fi

    rm -rf "$temp_root"
    [[ -n "$output" ]]
}

# shellcheck disable=SC2317
test_cmd_consolidate_rejects_non_0x01_credentials() {
    local temp_root temp_bin cast_log fixture source_pubkey target_pubkey runner output
    temp_root="$(mktemp -d)"
    temp_bin="$temp_root/bin"
    mkdir -p "$temp_bin"
    cast_log="$temp_root/cast.log"
    fixture="$PROJECT_ROOT/install/test/fixtures/validator_withdrawal_changes_inventory.json"
    # Index 101 carries 0x00 credentials; index 102 carries 0x01.
    source_pubkey="0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff00001111"
    target_pubkey="0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff000011112222"
    runner="$temp_root/run.sh"

    cat > "$temp_bin/cast" <<'EOF'
#!/bin/bash
set -euo pipefail
log_file="${CAST_LOG_FILE:?}"
echo "$*" >> "$log_file"
exit 1
EOF
    chmod +x "$temp_bin/cast"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_manage.sh"
load_local_validators() { cp "$fixture" "\$1"; }
print_local_validators() { :; }
query_execution_chain_id_hex() { echo 0x1; }
consolidation_source_ready() { :; }  # covered in test_consolidation_consolidate.sh
curl() {
    if [[ "\$*" == *eth_call* ]]; then
        echo '{"jsonrpc":"2.0","id":1,"result":"0x1"}'
        return 0
    fi
    command curl "\$@"
}
CONSOLIDATE_DRY_RUN=true cmd_consolidate
EOF
    chmod +x "$runner"

    if output="$(printf '%s\n%s\n' "$source_pubkey" "$target_pubkey" | PATH="$temp_bin:$PATH" CAST_LOG_FILE="$cast_log" bash "$runner" 2>&1)"; then
        return 1
    fi
    [[ "$output" == *"Source validator does not have 0x01 or 0x02 withdrawal credentials"* ]]
    [[ ! -e "$cast_log" || ! -s "$cast_log" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_detect_beacon_url_uses_prysm_http_port() {
    local output
    output="$(bash -c '
        source "$1"
        systemctl() {
            printf "%s\n" "/home/eth/prysm/prysm.sh beacon-chain --config-file=/home/eth/prysm/prysm_beacon_conf.yaml"
        }
        detect_beacon_url
    ' _ "$PROJECT_ROOT/install/utils/validator_manage.sh")"
    [[ "$output" == "http://127.0.0.1:3500" ]]
}

# shellcheck disable=SC2317
test_resolve_prysm_beacon_rpc_provider() {
    local output
    output="$(bash -c '
        source "$1"
        PRYSM_BEACON_RPC_PROVIDER="127.0.0.1:4900" resolve_prysm_beacon_rpc_provider "http://127.0.0.1:5052"
    ' _ "$PROJECT_ROOT/install/utils/validator_manage.sh")"
    [[ "$output" == "127.0.0.1:4900" ]]

    output="$(bash -c '
        source "$1"
        unset PRYSM_BEACON_RPC_PROVIDER
        resolve_prysm_beacon_rpc_provider "http://example.com:5052"
    ' _ "$PROJECT_ROOT/install/utils/validator_manage.sh")"
    [[ "$output" == "example.com:4000" ]]
}

# shellcheck disable=SC2317
test_do_exit_uses_prysm_rpc_provider() {
    local temp_root temp_bin prysm_log runner output pubkey_csv
    temp_root="$(mktemp -d)"
    temp_bin="$temp_root/bin"
    mkdir -p "$temp_bin" "$temp_root/secrets" "$temp_root/.eth2validators/prysm-wallet-v2"
    prysm_log="$temp_root/prysm.log"
    runner="$temp_root/run.sh"
    pubkey_csv="0x$(printf 'a%.0s' {1..96})"
    printf '%s
' 'validator-passphrase' > "$temp_root/secrets/pass.txt"

    cat > "$temp_bin/prysm.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
log_file="${PRYSM_LOG_FILE:?}"
printf '%s
' "$*" >> "$log_file"
exit 0
EOF
    chmod +x "$temp_bin/prysm.sh"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_manage.sh"
_do_exit prysm "http://127.0.0.1:5052" "$temp_bin/prysm.sh" "$pubkey_csv"
EOF
    chmod +x "$runner"

    output="$(HOME="$temp_root" PRYSM_LOG_FILE="$prysm_log" bash "$runner" 2>&1)"

    grep -Fq -- "--beacon-rpc-provider=127.0.0.1:4000" "$prysm_log"
    grep -Fq -- "--wallet-dir=$temp_root/.eth2validators/prysm-wallet-v2" "$prysm_log"
    grep -Fq -- "--public-keys=$pubkey_csv" "$prysm_log"
    [[ -n "$output" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_cmd_consolidate_dry_run_skips_signing_and_send() {
    local temp_root temp_bin cast_log fixture source_pubkey target_pubkey priv_key runner output
    temp_root="$(mktemp -d)"
    temp_bin="$temp_root/bin"
    mkdir -p "$temp_bin"
    cast_log="$temp_root/cast.log"
    fixture="$PROJECT_ROOT/install/test/fixtures/validator_withdrawal_changes_inventory.json"
    ok_fixture="$temp_root/validators_ok.json"
    write_all_0x01_fixture "$fixture" "$ok_fixture"
    source_pubkey="0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff00001111"
    target_pubkey="0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff000011112222"
    priv_key="0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"
    runner="$temp_root/run.sh"

    cat > "$temp_bin/cast" <<'EOF'
#!/bin/bash
set -euo pipefail
log_file="${CAST_LOG_FILE:?}"
echo "$*" >> "$log_file"
exit 1
EOF
    chmod +x "$temp_bin/cast"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_manage.sh"
load_local_validators() { cp "$ok_fixture" "\$1"; }
print_local_validators() { :; }
confirm_destructive() { echo "confirm_destructive should not be called" >&2; return 1; }
query_execution_chain_id_hex() { echo 0x1; }
consolidation_source_ready() { :; }  # covered in test_consolidation_consolidate.sh
curl() {
    if [[ "\$*" == *eth_call* ]]; then
        echo '{"jsonrpc":"2.0","id":1,"result":"0x1"}'
        return 0
    fi
    command curl "\$@"
}
CONSOLIDATE_DRY_RUN=true cmd_consolidate
EOF
    chmod +x "$runner"

    output="$(printf '%s
%s
%s
' "$source_pubkey" "$target_pubkey" "$priv_key" | PATH="$temp_bin:$PATH" CAST_LOG_FILE="$cast_log" bash "$runner" 2>&1)"

    [[ ! -e "$cast_log" || ! -s "$cast_log" ]]
    grep -Fq -- "Dry run requested. No keystore import or transaction will be sent." <<< "$output"
    grep -Fq -- "cast send" <<< "$output"

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_get_client_binary_parses_systemd_execstart() {
    local temp_root output
    temp_root="$(mktemp -d)"
    mkdir -p "$temp_root/bin"
    cat > "$temp_root/bin/systemctl" <<'EOF'
#!/bin/bash
printf '%s\n' '{ path=/home/eth/lighthouse/lighthouse ; argv[]=/home/eth/lighthouse/lighthouse vc --network mainnet ; ignore_errors=no ; start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0/0 }'
EOF
    chmod +x "$temp_root/bin/systemctl"

    output="$(PATH="$temp_root/bin:$PATH" bash -c 'source "$1"; get_client_binary' _ "$PROJECT_ROOT/install/utils/validator_manage.sh")"
    rm -rf "$temp_root"
    [[ "$output" == "/home/eth/lighthouse/lighthouse" ]]
}

# shellcheck disable=SC2317
test_cmd_consolidate_treats_malicious_rpc_hex_as_data() {
    local temp_root temp_bin cast_log fixture ok_fixture source_pubkey target_pubkey runner marker mode inject_chain output
    temp_root="$(mktemp -d)"
    temp_bin="$temp_root/bin"
    mkdir -p "$temp_bin"
    cast_log="$temp_root/cast.log"
    fixture="$PROJECT_ROOT/install/test/fixtures/validator_withdrawal_changes_inventory.json"
    ok_fixture="$temp_root/validators_ok.json"
    write_all_0x01_fixture "$fixture" "$ok_fixture"
    source_pubkey="0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff00001111"
    target_pubkey="0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff000011112222"
    runner="$temp_root/run.sh"

    cat > "$temp_bin/cast" <<'EOF'
#!/bin/bash
set -euo pipefail
log_file="${CAST_LOG_FILE:?}"
echo "$*" >> "$log_file"
exit 1
EOF
    chmod +x "$temp_bin/cast"

    cat > "$temp_root/inject_curl.py" <<'PYINJECT'
import json, os, sys
arg = " ".join(sys.argv[1:])
malicious = "eth_call" in arg or ("eth_chainId" in arg and os.environ.get("INJECT_CHAIN") == "1")
payload = "0x1' + str(__import__('os').system('touch " + os.environ["MARKER"] + "')) + '0x1" if malicious else "0x1"
print(json.dumps({"jsonrpc": "2.0", "id": 1, "result": payload}))
PYINJECT

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_manage.sh"
load_local_validators() { cp "$ok_fixture" "\$1"; }
print_local_validators() { :; }
curl() { python3 "$temp_root/inject_curl.py" "\$@"; }
CONSOLIDATE_DRY_RUN=true SRC_PUBKEY="$source_pubkey" TGT_PUBKEY="$target_pubkey" cmd_consolidate
EOF
    chmod +x "$runner"

    for mode in chain fee; do
        marker="$temp_root/injected_$mode"
        rm -f "$marker"
        inject_chain=""
        [[ "$mode" == "chain" ]] && inject_chain=1
        if output="$(PATH="$temp_bin:$PATH" CAST_LOG_FILE="$cast_log" MARKER="$marker" INJECT_CHAIN="$inject_chain" bash "$runner" 2>&1)"; then
            rm -rf "$temp_root"
            return 1
        fi
        [[ ! -e "$marker" ]]
        [[ ! -e "$cast_log" || ! -s "$cast_log" ]]
        if [[ "$mode" == "chain" ]]; then
            grep -Fq "invalid chainId" <<< "$output"
        else
            grep -Fq "invalid consolidation fee" <<< "$output"
        fi
    done

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_load_local_validators_propagates_client_failure() {
    local temp_root runner output rc
    temp_root="$(mktemp -d)"
    runner="$temp_root/run.sh"

    cat > "$temp_root/validator_list.sh" <<'EOF'
#!/bin/bash
echo "inventory client failed" >&2
exit 3
EOF
    chmod +x "$temp_root/validator_list.sh"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_manage.sh"
SCRIPT_DIR="$temp_root"
detect_client() { echo prysm; }
detect_beacon_url() { echo http://127.0.0.1:3500; }
get_client_binary() { echo /bin/true; }
cmd_exit
EOF
    chmod +x "$runner"

    rc=0
    output="$(bash "$runner" </dev/null 2>&1)" || rc=$?
    rm -rf "$temp_root"

    [[ "$rc" -ne 0 ]]
    [[ "$output" == *"validator_list.sh failed while loading local validators"* ]]
    [[ "$output" != *"No local validators found"* ]]
}

# shellcheck disable=SC2317
test_do_exit_uses_client_data_dirs() {
    local temp_root lodestar_log nimbus_log pubkey_csv runner output
    temp_root="$(mktemp -d)"
    mkdir -p "$temp_root/bin" "$temp_root/nimbus/build"
    lodestar_log="$temp_root/lodestar.log"
    nimbus_log="$temp_root/nimbus.log"
    pubkey_csv="0x$(printf 'a%.0s' {1..96})"

    cat > "$temp_root/bin/lodestar" <<'EOF'
#!/bin/bash
set -euo pipefail
printf '%s
' "$*" >> "$LODESTAR_LOG_FILE"
EOF
    chmod +x "$temp_root/bin/lodestar"

    cat > "$temp_root/nimbus/build/nimbus_beacon_node" <<'EOF'
#!/bin/bash
set -euo pipefail
printf '%s
' "$*" >> "$NIMBUS_LOG_FILE"
EOF
    chmod +x "$temp_root/nimbus/build/nimbus_beacon_node"
    cp "$temp_root/nimbus/build/nimbus_beacon_node" "$temp_root/nimbus/build/nimbus_validator_client"

    cat > "$temp_root/run.sh" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_manage.sh"
_do_exit lodestar "http://127.0.0.1:9596" "$temp_root/bin/lodestar" "$pubkey_csv"
_do_exit nimbus "http://127.0.0.1:5052" "$temp_root/nimbus/build/nimbus_validator_client" "$pubkey_csv"
EOF
    chmod +x "$temp_root/run.sh"

    output="$(HOME="$temp_root" LODESTAR_LOG_FILE="$lodestar_log" NIMBUS_LOG_FILE="$nimbus_log" bash "$temp_root/run.sh" 2>&1)"

    grep -Fq -- "--dataDir=$temp_root/.local/share/lodestar/validator" "$lodestar_log"
    grep -Fq -- "--data-dir=$temp_root/.local/share/nimbus" "$nimbus_log"
    grep -Fq -- "--validator=$pubkey_csv" "$nimbus_log"
    [[ -n "$output" ]]

    rm -rf "$temp_root"
}

echo "=========================================="
echo "Validator Manage Test Suite"
echo "=========================================="

run_test "resolve selection to pubkeys" test_resolve_selection_to_pubkeys
run_test "guard consolidation contract by chain" test_resolve_consolidation_contract_guard
run_test "reject 32-byte consolidation pubkeys" test_consolidation_rejects_32_byte_pubkeys
run_test "reject invalid consolidation pubkeys" test_cmd_consolidate_rejects_non_inventory_or_duplicate_pubkeys
run_test "reject consolidation without 0x01 credentials" test_cmd_consolidate_rejects_non_0x01_credentials
run_test "detect Prysm Beacon API port" test_detect_beacon_url_uses_prysm_http_port
run_test "resolve Prysm beacon RPC provider" test_resolve_prysm_beacon_rpc_provider
run_test "use Prysm RPC provider in exit flow" test_do_exit_uses_prysm_rpc_provider
run_test "dry-run skips signing and send" test_cmd_consolidate_dry_run_skips_signing_and_send
run_test "use temp keystore for consolidation" test_cmd_consolidate_uses_temp_keystore
run_test "parse binary path from systemd ExecStart" test_get_client_binary_parses_systemd_execstart
run_test "propagate validator_list failure instead of success" test_load_local_validators_propagates_client_failure
run_test "use per-client data dirs in exit flows" test_do_exit_uses_client_data_dirs
run_test "treat malicious consolidation RPC hex as data" test_cmd_consolidate_treats_malicious_rpc_hex_as_data

print_summary
