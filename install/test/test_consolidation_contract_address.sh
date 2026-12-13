#!/bin/bash
# Regression guard: the EIP-7251 consolidation contract address must be consistent
# across all scripts and docs, and must equal the value from the EIP-7251 spec.
# If the RPC is unreachable, the code-exists check is skipped with a visible skip notice.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PASS=0
FAIL=0

pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

echo "=========================================="
echo "Consolidation Contract Address Guard"
echo "=========================================="

# The one true address per EIP-7251 spec.
EXPECTED="0x0000BBdDc7CE488642fb579F8B00f3a590007251"

# Wrong address that was in docs before fix.
WRONG="0x00431F263cE400f4455c2dCf564e53007Ca4bbBb"

# --- Check scripts contain the correct address ---
if grep -rq "$EXPECTED" "$PROJECT_ROOT/install/utils/validator_manage.sh"; then
    pass "validator_manage.sh contains the correct contract address"
else
    fail "validator_manage.sh does NOT contain the expected EIP-7251 address ($EXPECTED)"
fi

if grep -rq "$EXPECTED" "$PROJECT_ROOT/docs/VALIDATOR_MANAGEMENT.md"; then
    pass "VALIDATOR_MANAGEMENT.md contains the correct contract address"
else
    fail "VALIDATOR_MANAGEMENT.md does NOT contain the expected EIP-7251 address ($EXPECTED)"
fi

# --- Reject the wrong address everywhere in scripts and docs ---
if grep -rq "$WRONG" "$PROJECT_ROOT/install/utils/validator_manage.sh"; then
    fail "validator_manage.sh contains the WRONG contract address ($WRONG)"
else
    pass "validator_manage.sh does not contain the stale wrong address"
fi

if grep -rq "$WRONG" "$PROJECT_ROOT/docs/VALIDATOR_MANAGEMENT.md"; then
    fail "VALIDATOR_MANAGEMENT.md contains the WRONG contract address ($WRONG)"
else
    pass "VALIDATOR_MANAGEMENT.md does not contain the stale wrong address"
fi

# --- Consistency: no other .sh or .md file references the wrong address ---
# Exclude this test file itself (it defines WRONG as a string to check against).
stale_files=$(grep -rl "$WRONG" "$PROJECT_ROOT" \
    --include="*.sh" --include="*.md" \
    --exclude-dir=".git" 2>/dev/null \
    | grep -v "$(basename "${BASH_SOURCE[0]}")" || true)
if [[ -z "$stale_files" ]]; then
    pass "No .sh or .md file references the stale wrong address"
else
    fail "Stale wrong address found in: $stale_files"
fi

# --- Optional: verify the correct address has code on mainnet ---
# Skip gracefully when no RPC is reachable.
EL_RPC="${EL_RPC_URL:-https://cloudflare-eth.com}"
code_check_result=$(curl -sf --max-time 8 \
    -X POST "$EL_RPC" \
    -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"method\":\"eth_getCode\",\"params\":[\"$EXPECTED\",\"latest\"],\"id\":1}" \
    2>/dev/null || echo "")

if [[ -z "$code_check_result" ]]; then
    echo "SKIP: eth_getCode check skipped (RPC unreachable: $EL_RPC)"
else
    has_code=$(python3 -c "
import json, sys
raw = sys.argv[1]
try:
    d = json.loads(raw)
    if 'error' in d:
        print('rpc_error')
    else:
        code = d.get('result', '0x')
        print('yes' if len(code) > 4 else 'no')
except Exception:
    print('parse_error')
" "$code_check_result" 2>/dev/null || echo "parse_error")
    case "$has_code" in
        yes)
            pass "EIP-7251 contract has code at $EXPECTED on mainnet"
            ;;
        no)
            fail "EIP-7251 contract has NO code at $EXPECTED on mainnet — address may be wrong"
            ;;
        rpc_error|parse_error)
            echo "SKIP: eth_getCode response could not be verified (RPC returned error or unparseable response)"
            ;;
    esac
fi

echo ""
echo "=========================================="
echo "Passed: $PASS  Failed: $FAIL"
echo "=========================================="

[[ $FAIL -eq 0 ]]
