#!/bin/bash
# Tests for PR4: credentials check-address EOA/EIP-7702/contract classification.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
VC="$ROOT_DIR/install/utils/validator_credentials.sh"
ETH2QS="$ROOT_DIR/scripts/eth2qs.sh"

PASS=0 FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

# Mock curl: return canned eth_getCode responses
mock_curl_eoa() {
    echo '{"jsonrpc":"2.0","id":1,"result":"0x"}'
}
mock_curl_eip7702() {
    echo '{"jsonrpc":"2.0","id":1,"result":"0xef01000000000000000000000000000000000001"}'
}
mock_curl_contract() {
    echo '{"jsonrpc":"2.0","id":1,"result":"0x6080604052"}'
}
mock_curl_error() {
    return 1
}

run_check() {
    local mock_fn="$1"; shift
    curl() { $mock_fn; }
    export -f curl
    bash -c "source \"$VC\"; curl() { $mock_fn; }; _query_address_type 'http://mock:8545' '0xDeaDbeefdEAdbeefdEadbEEFdeadbeEFdEaDbeeF'"
}

ADDR_VALID="0xDeaDbeefdEAdbeefdEadbEEFdeadbeEFdEaDbeeF"
ADDR_INVALID="not-an-address"

# 1. --address is required
OUT=$("$VC" check-address 2>&1 || true)
if echo "$OUT" | grep -q "required"; then
    pass "--address required when missing"
else
    fail "--address required when missing"
fi

# 2. Invalid address format rejected
OUT=$("$VC" check-address --address "$ADDR_INVALID" 2>&1 || true)
if echo "$OUT" | grep -q "Invalid address"; then
    pass "invalid address format rejected"
else
    fail "invalid address format rejected"
fi

# 2b. Non-hex chars after 0x rejected (0x + 40 g's)
OUT=$("$VC" check-address --address "0xgggggggggggggggggggggggggggggggggggggggg" 2>&1 || true)
if echo "$OUT" | grep -q "Invalid address"; then
    pass "0x + non-hex chars rejected"
else
    fail "0x + non-hex chars rejected"
fi

# 3. EOA classification + pubkey-exposure warning
OUT=$(bash -c "
    source \"$VC\"
    CHECK_ADDRESS=\"$ADDR_VALID\"
    EL_RPC='http://mock:8545'
    _query_address_type() { echo 'EOA'; }
    cmd_check_address
" 2>&1 || true)
if echo "$OUT" | grep -q "EOA" && echo "$OUT" | grep -q "secp256k1"; then
    pass "EOA classification shows pubkey-exposure warning"
else
    fail "EOA classification shows pubkey-exposure warning"
fi

# 4. EIP-7702 classification
OUT=$(bash -c "
    source \"$VC\"
    CHECK_ADDRESS=\"$ADDR_VALID\"
    EL_RPC='http://mock:8545'
    _query_address_type() { echo 'EIP-7702'; }
    cmd_check_address
" 2>&1 || true)
if echo "$OUT" | grep -q "EIP-7702" && echo "$OUT" | grep -q "secp256k1"; then
    pass "EIP-7702 classification warns about key exposure"
else
    fail "EIP-7702 classification warns about key exposure"
fi

# 5. contract wallet classification
OUT=$(bash -c "
    source \"$VC\"
    CHECK_ADDRESS=\"$ADDR_VALID\"
    EL_RPC='http://mock:8545'
    _query_address_type() { echo 'contract'; }
    cmd_check_address
" 2>&1 || true)
if echo "$OUT" | grep -iq "contract" && echo "$OUT" | grep -iq "rotation"; then
    pass "contract wallet classification recommends signer rotation"
else
    fail "contract wallet classification recommends signer rotation"
fi

# 6. Unreachable EL RPC exits non-zero
RC=0
OUT=$(bash -c "
    source \"$VC\"
    CHECK_ADDRESS=\"$ADDR_VALID\"
    EL_RPC='http://mock:8545'
    _query_address_type() { echo 'skip'; }
    cmd_check_address
" 2>&1) || RC=$?
if [[ $RC -ne 0 ]]; then
    pass "unreachable EL RPC exits non-zero"
else
    fail "unreachable EL RPC exits non-zero"
fi

# 7. eth2qs.sh routes credentials check-address
OUT=$("$ETH2QS" credentials check-address --help 2>&1 || true)
if echo "$OUT" | grep -q "check-address\|--address"; then
    pass "eth2qs credentials check-address routes to validator_credentials.sh"
else
    fail "eth2qs credentials check-address routes to validator_credentials.sh"
fi

echo "Summary: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
