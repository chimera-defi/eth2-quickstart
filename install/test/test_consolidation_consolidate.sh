#!/bin/bash
# Tests for PR3: credentials consolidate-prepare / consolidate-submit and
# non-interactive flags on install/utils/validator_manage.sh --consolidate.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
VM="$ROOT_DIR/install/utils/validator_manage.sh"
ETH2QS="$ROOT_DIR/scripts/eth2qs.sh"

export USE_MOCKS=true
TMP_DIR="$(mktemp -d)"
# shellcheck disable=SC2064
trap "rm -rf '$TMP_DIR'" EXIT

# EIP-7251 requires 0x01 withdrawal credentials on both validators. The shared
# fixture mixes 0x00/0x01/0x02 creds, so positive-path tests run against a copy
# patched to all-0x01; negative tests use the raw fixture via VM_FIXTURE.
FIXTURE_RAW="$ROOT_DIR/install/test/fixtures/validator_withdrawal_changes_inventory.json"
FIXTURE="$TMP_DIR/fixture_all_0x01.json"
python3 - "$FIXTURE_RAW" "$FIXTURE" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for v in d.get('validators', []):
    v.setdefault('validator', {})['withdrawal_credentials'] = ('0x02' if v.get('index') == '102' else '0x01') + '00' * 11 + 'ab' * 20
json.dump(d, open(sys.argv[2], 'w'))
PY

mkdir -p "$TMP_DIR/bin"
CAST_LOG="$TMP_DIR/cast.log"
cat > "$TMP_DIR/bin/cast" <<'EOF'
#!/bin/bash
echo "$*" >> "${CAST_LOG_FILE:?}"
EOF
chmod +x "$TMP_DIR/bin/cast"

PASS=0 FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

run_vm() {
    local chain_hex="$1"; shift
    local fixture="${VM_FIXTURE:-$FIXTURE}"
    local out_rc=0
    PATH="$TMP_DIR/bin:$PATH" CAST_LOG_FILE="$CAST_LOG" FIXTURE="$fixture" CHAIN_HEX="$chain_hex" bash -c '
        source "$1"
        load_local_validators() { cp "$FIXTURE" "$1"; }
        print_local_validators() { :; }
        curl() {
            if [[ "$*" == *eth_chainId* ]]; then
                echo "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"$CHAIN_HEX\"}"
            elif [[ "$*" == *eth_call* ]]; then
                echo "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0xde0b6b3a7640000\"}"
            else
                command curl "$@"
            fi
        }
        '"$*"'
    ' _ "$VM" || out_rc=$?
    return "$out_rc"
}

PK1="0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999"
PK2="0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaa"
PK3="0xccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbb"

# 1. eth2qs.sh consolidate-prepare --help & bad pubkey format rejected
if "$ETH2QS" credentials consolidate-prepare --help 2>&1 | grep -q -- "--source-pubkey"; then
    pass "eth2qs consolidate-prepare forwards --help"
else
    fail "eth2qs consolidate-prepare forwards --help"
fi

if ! "$ETH2QS" credentials consolidate-prepare --source-pubkey "not-a-pubkey" --target-pubkey "$PK2" >/dev/null 2>&1; then
    pass "bad pubkey format rejected"
else
    fail "bad pubkey format rejected"
fi

# 2. --dry-run with --source-pubkey / --target-pubkey / --el-rpc skips prompts & cast
rm -f "$CAST_LOG"
OUT=$(run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; EL_RPC="http://mock-el:8545"; cmd_consolidate' </dev/null 2>&1)
if echo "$OUT" | grep -q "Calldata: 0x" && echo "$OUT" | grep -q "1.00000000 ETH" && echo "$OUT" | grep -q "http://mock-el:8545" && [[ ! -s "$CAST_LOG" ]]; then
    pass "dry-run prints fee/calldata/el-rpc without calling cast"
else
    fail "dry-run prints fee/calldata/el-rpc without calling cast"
fi

# 3. Self-upgrade path (--source-pubkey X --target-pubkey X)
OUT=$(run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK1"'"; cmd_consolidate' </dev/null 2>&1)
if echo "$OUT" | grep -q "Self-consolidation:" && echo "$OUT" | grep -q "Calldata: 0x"; then
    pass "self-upgrade path (--source-pubkey X --target-pubkey X)"
else
    fail "self-upgrade path (--source-pubkey X --target-pubkey X)"
fi

# 4. Mainnet contract with wrong chainId rejected
if ! OUT=$(run_vm "0x5" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; cmd_consolidate' </dev/null 2>&1); then
    if echo "$OUT" | grep -q "requires chainId 1"; then
        pass "mainnet contract with wrong chainId rejected"
    else
        fail "mainnet contract with wrong chainId rejected (unexpected msg)"
    fi
else
    fail "mainnet contract with wrong chainId rejected (expected non-zero)"
fi

# 5. --yes skips confirm_destructive and submits via cast
rm -f "$CAST_LOG"
OUT=$(run_vm "0x1" 'AUTO_YES=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; confirm_destructive() { echo "UNEXPECTED_PROMPT"; return 1; }; prepare_consolidation_signer() { echo "/tmp/mock-ks.json"; }; cmd_consolidate' <<< "0xdeadbeef" 2>&1)
EXPECTED_CALLDATA="0x${PK1#0x}${PK2#0x}"
if ! echo "$OUT" | grep -q "UNEXPECTED_PROMPT" && [[ -s "$CAST_LOG" ]] \
    && grep -q "^send 0x0000BBdDc7CE488642fb579F8B00f3a590007251" "$CAST_LOG" \
    && grep -qF -- "--data $EXPECTED_CALLDATA" "$CAST_LOG" \
    && grep -qF -- "--value 1000000000000000000wei" "$CAST_LOG"; then
    pass "--yes skips confirmation prompt and submits"
else
    fail "--yes skips confirmation prompt and submits"
fi

# 6. Source validator without 0x01 credentials is rejected before any TX
rm -f "$CAST_LOG"
if OUT=$(VM_FIXTURE="$FIXTURE_RAW" run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; cmd_consolidate' </dev/null 2>&1); then
    fail "source with 0x00 credentials rejected"
else
    if echo "$OUT" | grep -q "Source validator does not have 0x01 or 0x02 withdrawal credentials" && [[ ! -s "$CAST_LOG" ]]; then
        pass "source with 0x00 credentials rejected"
    else
        fail "source with 0x00 credentials rejected (unexpected output)"
    fi
fi

# 7. Merge target without 0x02 credentials is rejected before any TX
rm -f "$CAST_LOG"
if OUT=$(VM_FIXTURE="$FIXTURE_RAW" run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK3"'"; TGT_PUBKEY="'"$PK2"'"; cmd_consolidate' </dev/null 2>&1); then
    fail "target without 0x02 credentials rejected"
else
    if echo "$OUT" | grep -q "Target validator does not have 0x02 withdrawal credentials" && [[ ! -s "$CAST_LOG" ]]; then
        pass "target without 0x02 credentials rejected"
    else
        fail "target without 0x02 credentials rejected (unexpected output)"
    fi
fi

# 8. Self-consolidation still requires 0x01 credentials
rm -f "$CAST_LOG"
if OUT=$(VM_FIXTURE="$FIXTURE_RAW" run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK1"'"; cmd_consolidate' </dev/null 2>&1); then
    fail "self-consolidation with 0x00 credentials rejected"
else
    if echo "$OUT" | grep -q "Self-consolidation requires 0x01 withdrawal credentials" && [[ ! -s "$CAST_LOG" ]]; then
        pass "self-consolidation with 0x00 credentials rejected"
    else
        fail "self-consolidation with 0x00 credentials rejected (unexpected output)"
    fi
fi

# 9. Non-active validator (active_exiting) is rejected even with 0x01 creds
FIXTURE_EXITING="$TMP_DIR/fixture_exiting.json"
python3 - "$FIXTURE" "$FIXTURE_EXITING" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for v in d.get('validators', []):
    if v.get('index') == '101':
        v['status'] = 'active_exiting'
json.dump(d, open(sys.argv[2], 'w'))
PY
rm -f "$CAST_LOG"
if OUT=$(VM_FIXTURE="$FIXTURE_EXITING" run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; cmd_consolidate' </dev/null 2>&1); then
    fail "exiting validator rejected"
else
    if echo "$OUT" | grep -q "Source validator is not active (status: active_exiting)" && [[ ! -s "$CAST_LOG" ]]; then
        pass "exiting validator rejected"
    else
        fail "exiting validator rejected (unexpected output)"
    fi
fi

echo "Summary: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
