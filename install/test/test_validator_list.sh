#!/bin/bash

set -Eeuo pipefail
# shellcheck disable=SC2317

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

# shellcheck disable=SC2317
test_query_beacon_validators_normalizes_prefixed_pubkeys() {
    local temp_root runner url_log output_json
    temp_root="$(mktemp -d)"
    runner="$temp_root/run.sh"
    url_log="$temp_root/url.log"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_list.sh"
curl() {
    printf '%s\n' "\$*" >> "$temp_root/url.log"
    cat <<'JSONEOF'
{"data":[{"index":"1","balance":"32000000000","validator":{"pubkey":"0x1111111111111111111111111111111111111111111111111111111111111111","withdrawal_credentials":"0x0100000000000000000000000000000000000000000000000000000000000000"}}]}
JSONEOF
}
query_beacon_validators "http://127.0.0.1:5052" "$temp_root/out.json" 0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
cat "$temp_root/out.json"
EOF
    chmod +x "$runner"

    output_json="$(bash "$runner")"

    if grep -q '0x0x' "$url_log"; then
        return 1
    fi
    grep -q 'id=0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa,0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$url_log"
    python3 -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["data"]))' "$temp_root/out.json" | grep -q '^1$'
    [[ -n "$output_json" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_query_beacon_validators_marks_http_error_failed() {
    local temp_root runner output
    temp_root="$(mktemp -d)"
    runner="$temp_root/run.sh"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_list.sh"
curl() {
    local has_fail=0 arg
    for arg in "\$@"; do
        case "\$arg" in
            -f*|--fail*) has_fail=1 ;;
        esac
    done
    if [[ "\$has_fail" -eq 0 ]]; then
        echo '{"code":500,"message":"internal error"}'
        return 0
    fi
    return 22
}
query_beacon_validators "http://127.0.0.1:5052" "$temp_root/out.json" 0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
printf 'status=%s\n' "\$BEACON_QUERY_STATUS"
cat "$temp_root/out.json"
EOF
    chmod +x "$runner"

    output="$(bash "$runner")"
    rm -rf "$temp_root"

    [[ "$output" == *"status=failed"* ]]
    [[ "$output" == *'{"data":[]}'* ]]
}

# shellcheck disable=SC2317
test_batches_validator_queries() {
    local temp_root runner output_json validator_count call_count first_call second_call
    temp_root="$(mktemp -d)"
    runner="$temp_root/run.sh"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_list.sh"
CALLS_FILE="$temp_root/calls.txt"
: > "\$CALLS_FILE"
query_beacon_validators() {
    echo "\$(( \$# - 2 ))" >> "\$CALLS_FILE"
    local out_file="\$2"
    local row_count="\$(( \$# - 2 ))"
    python3 - "\$out_file" "\$row_count" <<'PYEOF'
import json, sys
out_file = sys.argv[1]
row_count = int(sys.argv[2])
rows = []
for i in range(row_count):
    rows.append({
        "index": str(i),
        "balance": str(32000000000),
        "validator": {
            "pubkey": f"0x{i:096x}",
            "withdrawal_credentials": "0x0100000000000000000000000000000000000000000000000000000000000000",
        },
    })
with open(out_file, 'w') as fh:
    json.dump({"data": rows}, fh)
PYEOF
}
query_beacon_validators_batched "http://127.0.0.1:5052" "$temp_root/out.json" "\$@"
cat "$temp_root/out.json"
EOF
    chmod +x "$runner"

    mapfile -t pubkeys < <(python3 - <<'PYEOF'
for i in range(1, 102):
    print(f"0x{i:096x}")
PYEOF
)

    output_json="$(bash "$runner" "${pubkeys[@]}")"

    call_count="$(wc -l < "$temp_root/calls.txt")"
    first_call="$(sed -n '1p' "$temp_root/calls.txt")"
    second_call="$(sed -n '2p' "$temp_root/calls.txt")"
    validator_count="$(python3 -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["data"]))' "$temp_root/out.json")"

    rm -rf "$temp_root"

    [[ "$call_count" -eq 2 ]]
    [[ "$first_call" -eq 100 ]]
    [[ "$second_call" -eq 1 ]]
    [[ "$validator_count" -eq 101 ]]
    [[ -n "$output_json" ]]
}

# shellcheck disable=SC2317
test_filters_validator_rows() {
    local temp_root input output filtered_count filtered_index
    temp_root="$(mktemp -d)"
    input="$temp_root/input.json"
    output="$temp_root/output.json"

    cat > "$input" <<'JSONEOF'
{"data":[
  {"index":"1","balance":"31000000000","status":"active_ongoing","validator":{"withdrawal_credentials":"0x0100000000000000000000000000000000000000000000000000000000000000"}},
  {"index":"2","balance":"32000000000","status":"active_ongoing","validator":{"withdrawal_credentials":"0x0100000000000000000000000000000000000000000000000000000000000000"}},
  {"index":"3","balance":"33000000000","status":"active_exiting","validator":{"withdrawal_credentials":"0x0200000000000000000000000000000000000000000000000000000000000000"}}
]}
JSONEOF

    bash -c '
        source "$1"
        MIN_BALANCE=32
        MAX_BALANCE=32
        WITHDRAWAL_TYPE=0x01
        STATUS_FILTER=ongoing
        filter_validator_rows "$2" "$3"
    ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$input" "$output"

    filtered_count="$(python3 -c 'import json, sys; print(len(json.load(open(sys.argv[1]))["data"]))' "$output")"
    filtered_index="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["data"][0]["index"])' "$output")"

    rm -rf "$temp_root"

    [[ "$filtered_count" -eq 1 ]]
    [[ "$filtered_index" == "2" ]]
}

# shellcheck disable=SC2317
test_filters_validator_rows_rejects_malformed_input() {
    local temp_root input output rc err
    temp_root="$(mktemp -d)"
    input="$temp_root/input.json"
    output="$temp_root/output.json"
    printf 'not json' > "$input"

    rc=0
    err=$(bash -c '
        source "$1"
        MIN_BALANCE=""
        MAX_BALANCE=""
        WITHDRAWAL_TYPE=""
        STATUS_FILTER=""
        filter_validator_rows "$2" "$3"
    ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$input" "$output" 2>&1 >/dev/null) || rc=$?
    if [[ "$rc" != "2" || "$err" == *Traceback* || -z "$err" ]]; then
        rm -rf "$temp_root"
        return 1
    fi

    printf '{"data":[{"balance":"abc"},null,{"balance":"32000000000","validator":null}]}' > "$input"
    bash -c '
        source "$1"
        MIN_BALANCE=""
        MAX_BALANCE=""
        WITHDRAWAL_TYPE=""
        STATUS_FILTER=""
        filter_validator_rows "$2" "$3"
    ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$input" "$output"
    if [[ "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["data"]))' "$output")" != "1" ]]; then
        rm -rf "$temp_root"
        return 1
    fi

    for bad in nan inf; do
        rc=0
        err=$(bash -c '
            source "$1"
            MIN_BALANCE="$4"
            MAX_BALANCE=""
            WITHDRAWAL_TYPE=""
            STATUS_FILTER=""
            filter_validator_rows "$2" "$3"
        ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$input" "$output" "$bad" 2>&1 >/dev/null) || rc=$?
        if [[ "$rc" != "2" || "$err" == *Traceback* ]]; then
            rm -rf "$temp_root"
            return 1
        fi
    done

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_malformed_rows_display_and_concurrent_filter() {
    local temp_root input output table_out rc i pid
    local pids=()
    temp_root="$(mktemp -d)"
    input="$temp_root/input.json"
    output="$temp_root/output.json"
    printf '%s' '{"data":[{"balance":"NaN"},{"balance":true},{"balance":"32000000000","validator":null}]}' > "$input"

    bash -c '
        source "$1"
        MIN_BALANCE=""
        MAX_BALANCE=""
        WITHDRAWAL_TYPE=""
        STATUS_FILTER=""
        filter_validator_rows "$2" "$3"
    ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$input" "$output"
    if [[ "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["data"]))' "$output")" != "1" ]]; then
        rm -rf "$temp_root"
        return 1
    fi

    rc=0
    table_out=$(bash -c '
        source "$1"
        print_table "$2"
    ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$output" 2>&1) || rc=$?
    if [[ "$rc" != "0" || "$table_out" == *Traceback* || "$table_out" != *"1 validator(s)"* ]]; then
        rm -rf "$temp_root"
        return 1
    fi

    for i in 1 2 3 4 5 6; do
        bash -c '
            source "$1"
            MIN_BALANCE=""
            MAX_BALANCE=""
            WITHDRAWAL_TYPE=""
            STATUS_FILTER=""
            filter_validator_rows "$2" "$3"
        ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$input" "$output" &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "$pid" || { rm -rf "$temp_root"; return 1; }
    done
    if [[ "$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["data"]))' "$output")" != "1" ]]; then
        rm -rf "$temp_root"
        return 1
    fi
    if compgen -G "$temp_root/.validator-list-*" >/dev/null; then
        rm -rf "$temp_root"
        return 1
    fi

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_prysm_pubkey_discovery_uses_cli_fallback() {
    local temp_root pubkey_a pubkey_b output
    temp_root="$(mktemp -d)"
    pubkey_a="0x$(printf 'a%.0s' {1..96})"
    pubkey_b="0x$(printf 'b%.0s' {1..96})"

    mkdir -p "$temp_root/prysm" "$temp_root/.eth2validators/prysm-wallet-v2/direct/accounts" "$temp_root/secrets"

    cat > "$temp_root/prysm/prysm.sh" <<EOF
#!/bin/bash
set -euo pipefail
if [[ "\$1" != "validator" || "\$2" != "accounts" || "\$3" != "list" ]]; then
    echo "unexpected prysm command: \$*" >&2
    exit 1
fi
cat <<'OUT'
Account 1: ${pubkey_a}
Account 2: ${pubkey_b}
OUT
EOF
    chmod +x "$temp_root/prysm/prysm.sh"

    cat > "$temp_root/.eth2validators/prysm-wallet-v2/direct/accounts/all-accounts.keystore.json" <<'EOF'
{"wallet":"placeholder"}
EOF
    printf '%s
' 'test-passphrase' > "$temp_root/secrets/pass.txt"

    output="$(bash -c '
        source "$1"
        HOME="$2" find_pubkeys prysm
    ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$temp_root")"

    [[ "$output" == "${pubkey_a#0x}"$'
'"${pubkey_b#0x}" ]]

    rm -rf "$temp_root"
}

# shellcheck disable=SC2317
test_find_pubkeys_scans_multiple_keystores() {
    local temp_root pubkey_a pubkey_b pubkey_c output
    temp_root="$(mktemp -d)"
    pubkey_a="$(printf 'a%.0s' {1..96})"
    pubkey_b="$(printf 'b%.0s' {1..96})"
    pubkey_c="$(printf 'c%.0s' {1..96})"

    mkdir -p "$temp_root/.lighthouse/mainnet/validators/nested"
    printf '{"pubkey":"0x%s"}\n' "$pubkey_a" > "$temp_root/.lighthouse/mainnet/validators/a.json"
    printf '{"crypto":{"pub_key":"%s"}}\n' "$pubkey_b" > "$temp_root/.lighthouse/mainnet/validators/nested/b.json"
    printf '{"validator-pubkey":"0X%s"}\n' "$pubkey_c" > "$temp_root/.lighthouse/mainnet/validators/c.json"
    printf 'not json\n' > "$temp_root/.lighthouse/mainnet/validators/bad.json"

    output="$(bash -c '
        source "$1"
        HOME="$2" find_pubkeys lighthouse
    ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$temp_root")"

    rm -rf "$temp_root"

    [[ "$output" == "$pubkey_a"$'\n'"$pubkey_b"$'\n'"$pubkey_c" ]]
}

# shellcheck disable=SC2317
test_find_pubkeys_tolerates_empty_pubkey_and_keeps_cli_fallback() {
    local temp_root pubkey_a pubkey_b output rc
    temp_root="$(mktemp -d)"
    pubkey_a="$(printf 'a%.0s' {1..96})"
    pubkey_b="$(printf 'b%.0s' {1..96})"

    mkdir -p "$temp_root/prysm" "$temp_root/.eth2validators/prysm-wallet-v2/direct/accounts" \
        "$temp_root/secrets"
    printf '{"pubkey":""}\n' > "$temp_root/prysm/empty.json"
    printf '{"pubkey":"0x%s"}\n' "$pubkey_a" > "$temp_root/prysm/a.json"

    cat > "$temp_root/prysm/prysm.sh" <<EOF
#!/bin/bash
set -euo pipefail
echo "Account 1: 0x${pubkey_b}"
EOF
    chmod +x "$temp_root/prysm/prysm.sh"
    printf '{}\n' > "$temp_root/.eth2validators/prysm-wallet-v2/direct/accounts/all-accounts.keystore.json"
    printf 'test-passphrase\n' > "$temp_root/secrets/pass.txt"

    output="$(bash -c '
        source "$1"
        HOME="$2" find_pubkeys prysm
    ' _ "$PROJECT_ROOT/install/utils/validator_list.sh" "$temp_root")"
    rc=$?

    rm -rf "$temp_root"

    [[ $rc -eq 0 ]]
    [[ "$output" == "$pubkey_a"$'\n'"$pubkey_b" ]]
}

# shellcheck disable=SC2317
test_main_fails_when_prysm_cli_fails() {
    local temp_root runner output rc
    temp_root="$(mktemp -d)"
    runner="$temp_root/run.sh"
    mkdir -p "$temp_root/prysm" "$temp_root/.eth2validators/prysm-wallet-v2/direct/accounts" "$temp_root/secrets"
    printf '{}\n' > "$temp_root/.eth2validators/prysm-wallet-v2/direct/accounts/all-accounts.keystore.json"
    printf 'pass\n' > "$temp_root/secrets/pass.txt"

    cat > "$temp_root/prysm/prysm.sh" <<'EOF'
#!/bin/bash
echo "prysm cli failed" >&2
exit 9
EOF
    chmod +x "$temp_root/prysm/prysm.sh"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_list.sh"
detect_client() { echo prysm; }
detect_beacon_url() { echo http://127.0.0.1:3500; }
JSON_OUTPUT=true
main
EOF
    chmod +x "$runner"

    rc=0
    output="$(HOME="$temp_root" bash "$runner" 2>&1)" || rc=$?
    rm -rf "$temp_root"

    [[ "$rc" -ne 0 ]]
    [[ "$output" == *'"error": "keystore_discovery_failed"'* || "$output" == *'"error":"keystore_discovery_failed"'* ]]
}

# shellcheck disable=SC2317
test_main_allows_prysm_cli_with_no_accounts() {
    local temp_root runner output rc
    temp_root="$(mktemp -d)"
    runner="$temp_root/run.sh"
    mkdir -p "$temp_root/prysm" "$temp_root/.eth2validators/prysm-wallet-v2/direct/accounts" "$temp_root/secrets"
    printf '{}\n' > "$temp_root/.eth2validators/prysm-wallet-v2/direct/accounts/all-accounts.keystore.json"
    printf 'pass\n' > "$temp_root/secrets/pass.txt"

    cat > "$temp_root/prysm/prysm.sh" <<'EOF'
#!/bin/bash
echo "No accounts found"
exit 0
EOF
    chmod +x "$temp_root/prysm/prysm.sh"

    cat > "$runner" <<EOF
#!/bin/bash
set -euo pipefail
source "$PROJECT_ROOT/install/utils/validator_list.sh"
detect_client() { echo prysm; }
detect_beacon_url() { echo http://127.0.0.1:3500; }
JSON_OUTPUT=true
main
EOF
    chmod +x "$runner"

    rc=0
    output="$(HOME="$temp_root" bash "$runner" 2>&1)" || rc=$?
    rm -rf "$temp_root"

    [[ "$rc" -eq 0 ]]
    [[ "$output" == *'"error": "no_keystores_found"'* || "$output" == *'"error":"no_keystores_found"'* ]]
}

echo "=========================================="
echo "Validator List Test Suite"
echo "=========================================="

run_test "normalize prefixed validator pubkeys" test_query_beacon_validators_normalizes_prefixed_pubkeys
run_test "query beacon validators marks HTTP errors failed" test_query_beacon_validators_marks_http_error_failed
run_test "batch beacon validator queries" test_batches_validator_queries
run_test "filter validator rows" test_filters_validator_rows
run_test "filter validator rows rejects malformed input" test_filters_validator_rows_rejects_malformed_input
run_test "malformed rows display and concurrent filter" test_malformed_rows_display_and_concurrent_filter
run_test "prysm pubkey discovery uses cli fallback" test_prysm_pubkey_discovery_uses_cli_fallback
run_test "find_pubkeys scans multiple keystores" test_find_pubkeys_scans_multiple_keystores
run_test "find_pubkeys tolerates empty pubkey and keeps cli fallback" test_find_pubkeys_tolerates_empty_pubkey_and_keeps_cli_fallback
run_test "main fails when prysm cli fails" test_main_fails_when_prysm_cli_fails
run_test "main allows prysm cli with no accounts" test_main_allows_prysm_cli_with_no_accounts

print_summary
