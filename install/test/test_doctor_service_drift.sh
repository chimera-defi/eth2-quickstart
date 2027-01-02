#!/bin/bash

set -Eeuo pipefail
# shellcheck disable=SC2317

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

# shellcheck disable=SC2317
setup_fake_repo() {
    local temp_root
    temp_root="$(mktemp -d)"
    mkdir -p "$temp_root/install/utils" "$temp_root/lib" "$temp_root/config" "$temp_root/bin"

    cp "$PROJECT_ROOT/install/utils/doctor.sh" "$temp_root/install/utils/doctor.sh"
    chmod +x "$temp_root/install/utils/doctor.sh"

    cat > "$temp_root/exports.sh" <<'EOF'
#!/bin/bash
export FEE_RECIPIENT="0x1111111111111111111111111111111111111111"
EOF

    cat > "$temp_root/config/user_config.env" <<'EOF'
FEE_RECIPIENT="0x1111111111111111111111111111111111111111"
EOF

    cat > "$temp_root/lib/common_functions.sh" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
RED=''
GREEN=''
YELLOW=''
BLUE=''
NC=''
check_service_status() {
    case "$1" in
        eth1) printf '%s\n' "${MOCK_ETH1_STATUS:-running}" ;;
        cl) printf '%s\n' "${MOCK_CL_STATUS:-disabled}" ;;
        validator|mev|commit-boost-pbs|commit-boost-signer|fail2ban) printf '%s\n' "disabled" ;;
        *) printf '%s\n' "not_installed" ;;
    esac
}
check_port() { return 1; }
log_info() { printf '[INFO] %s\n' "$*"; }
log_warn() { printf '[WARN] %s\n' "$*"; }
log_error() { printf '[ERROR] %s\n' "$*" >&2; }
EOF
    sed -n '/^json_escape() {$/,/^}$/p' "$PROJECT_ROOT/lib/common_functions.sh" >> "$temp_root/lib/common_functions.sh"
    sed -n '/^is_valid_fee_recipient() {$/,/^}$/p' "$PROJECT_ROOT/lib/common_functions.sh" >> "$temp_root/lib/common_functions.sh"

    cat > "$temp_root/bin/systemctl" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
if [[ "$1" == "cat" && "$2" == "eth1" ]]; then
    cat <<'UNIT'
[Service]
ExecStart=/root/ethrex/ethrex --network mainnet
UNIT
    exit 0
fi
if [[ "$1" == "show" && "$2" == "eth1" && "$3" == "-p" && "$4" == "MainPID" && "$5" == "--value" ]]; then
    printf '4242\n'
    exit 0
fi
if [[ "$1" == "show" ]]; then
    printf '\n'
    exit 0
fi
exit 0
EOF

    cat > "$temp_root/bin/ps" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
printf '/usr/bin/geth --datadir /root/.ethereum\n'
EOF

    cat > "$temp_root/bin/curl" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
if [[ "${MOCK_CURL_MODE:-ok}" == "fail" ]]; then
    exit 7
fi
if [[ -n "${MOCK_CURL_BODY:-}" ]]; then
    printf '%s\n' "$MOCK_CURL_BODY"
fi
exit 0
EOF

    cat > "$temp_root/bin/host" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
exit 0
EOF

    cat > "$temp_root/bin/nslookup" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
exit 0
EOF

    cat > "$temp_root/bin/ufw" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
printf 'Status: active\n'
EOF

    chmod +x \
        "$temp_root/exports.sh" \
        "$temp_root/lib/common_functions.sh" \
        "$temp_root/bin/systemctl" \
        "$temp_root/bin/ps" \
        "$temp_root/bin/curl" \
        "$temp_root/bin/host" \
        "$temp_root/bin/nslookup" \
        "$temp_root/bin/ufw"

    printf '%s\n' "$temp_root"
}

# shellcheck disable=SC2317
test_doctor_reports_service_unit_drift_in_json() {
    local temp_root output
    temp_root="$(setup_fake_repo)"

    # doctor.sh --json exits non-zero whenever the overall status is "fail" —
    # e.g. a small CI runner fails the disk-space minimum. This test only cares
    # about the service-unit-drift check, so capture the JSON regardless of exit
    # code rather than letting a failing environment check abort the assertion.
    output="$(PATH="$temp_root/bin:$PATH" "$temp_root/install/utils/doctor.sh" --json)" || true

    if ! jq -e '.checks[] | select(.name == "Execution client (eth1): Service unit drift detected" and .status == "warn") | .details == "Unit expects ethrex but runtime is geth"' >/dev/null <<< "$output"; then
        rm -rf "$temp_root"
        return 1
    fi

    rm -rf "$temp_root"
}

test_doctor_reports_dead_client_rpc() {
    local temp_root output
    temp_root="$(setup_fake_repo)"
    output="$(PATH="$temp_root/bin:$PATH" MOCK_CURL_MODE=fail "$temp_root/install/utils/doctor.sh" --json)" || true
    if ! jq -e '.checks[] | select(.name == "Execution client (eth1): RPC unreachable" and .status == "fail")' >/dev/null <<< "$output"; then
        rm -rf "$temp_root"
        return 1
    fi
    rm -rf "$temp_root"
}

test_doctor_reports_syncing_execution_client() {
    local temp_root output
    temp_root="$(setup_fake_repo)"
    output="$(PATH="$temp_root/bin:$PATH" MOCK_CURL_BODY='{"jsonrpc":"2.0","id":1,"result":{"currentBlock":"0x1","highestBlock":"0x2"}}' "$temp_root/install/utils/doctor.sh" --json)" || true
    if ! jq -e '.checks[] | select(.name == "Execution client (eth1): Syncing" and .status == "warn")' >/dev/null <<< "$output"; then
        rm -rf "$temp_root"
        return 1
    fi
    rm -rf "$temp_root"
}

test_doctor_reports_syncing_consensus_client() {
    local temp_root output
    temp_root="$(setup_fake_repo)"
    output="$(PATH="$temp_root/bin:$PATH" MOCK_CL_STATUS=running MOCK_CURL_BODY='{"data":{"is_syncing":true,"sync_distance":"12"}}' "$temp_root/install/utils/doctor.sh" --json)" || true
    if ! jq -e '.checks[] | select(.name == "Consensus client (cl): Syncing" and .status == "warn")' >/dev/null <<< "$output"; then
        rm -rf "$temp_root"
        return 1
    fi
    rm -rf "$temp_root"
}

test_doctor_reports_synced_client_endpoints() {
    local temp_root output
    temp_root="$(setup_fake_repo)"
    output="$(PATH="$temp_root/bin:$PATH" MOCK_CURL_BODY='{"result":false,"data":{"is_syncing":false}}' "$temp_root/install/utils/doctor.sh" --json)" || true
    if ! jq -e '.checks[] | select(.name == "Execution client (eth1): Synced" and .status == "pass")' >/dev/null <<< "$output"; then
        rm -rf "$temp_root"
        return 1
    fi
    rm -rf "$temp_root"
}

test_doctor_reports_synced_nethermind_at_tip() {
    local temp_root output
    temp_root="$(setup_fake_repo)"
    output="$(PATH="$temp_root/bin:$PATH" MOCK_CURL_BODY='{"jsonrpc":"2.0","id":1,"result":{"currentBlock":"0x2","highestBlock":"0x2"}}' "$temp_root/install/utils/doctor.sh" --json)" || true
    if ! jq -e '.checks[] | select(.name == "Execution client (eth1): Synced" and .status == "pass")' >/dev/null <<< "$output"; then
        rm -rf "$temp_root"
        return 1
    fi
    if jq -e '.checks[] | select(.name == "Execution client (eth1): Syncing")' >/dev/null <<< "$output"; then
        rm -rf "$temp_root"
        return 1
    fi
    rm -rf "$temp_root"
}

test_doctor_does_not_report_synced_at_block_zero() {
    local temp_root output
    temp_root="$(setup_fake_repo)"
    output="$(PATH="$temp_root/bin:$PATH" MOCK_CURL_BODY='{"jsonrpc":"2.0","id":1,"result":{"currentBlock":"0x0","highestBlock":"0x0"}}' "$temp_root/install/utils/doctor.sh" --json)" || true
    if ! jq -e '.checks[] | select(.name == "Execution client (eth1): Syncing" and .status == "warn")' >/dev/null <<< "$output"; then
        rm -rf "$temp_root"
        return 1
    fi
    rm -rf "$temp_root"
}

echo "=========================================="
echo "Doctor Service Drift Test Suite"
echo "=========================================="

run_test "doctor reports service unit drift in json output" test_doctor_reports_service_unit_drift_in_json
run_test "doctor reports dead client RPC in json output" test_doctor_reports_dead_client_rpc
run_test "doctor reports syncing execution client" test_doctor_reports_syncing_execution_client
run_test "doctor reports syncing consensus client" test_doctor_reports_syncing_consensus_client
run_test "doctor reports synced client endpoints" test_doctor_reports_synced_client_endpoints
run_test "doctor reports synced nethermind at tip" test_doctor_reports_synced_nethermind_at_tip
run_test "doctor does not report synced at block zero" test_doctor_does_not_report_synced_at_block_zero

print_summary
