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

# EIP-7251: source 0x01/0x02, merge target 0x02. The shared fixture mixes
# 0x00/0x01/0x02 creds, so positive-path tests run against a copy patched to
# 0x01 (index 102 = 0x02); negative tests use the raw fixture via VM_FIXTURE.
FIXTURE_RAW="$ROOT_DIR/install/test/fixtures/validator_withdrawal_changes_inventory.json"
FIXTURE="$TMP_DIR/fixture_all_0x01.json"
python3 - "$FIXTURE_RAW" "$FIXTURE" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for v in d.get('validators', []):
    v.setdefault('validator', {})['withdrawal_credentials'] = ('0x02' if v.get('index') == '102' else '0x01') + '00' * 11 + 'ab' * 20
    v['validator']['activation_epoch'] = '744'  # 256 epochs before the mock head (epoch 1000)
json.dump(d, open(sys.argv[2], 'w'))
PY

mkdir -p "$TMP_DIR/bin"
CAST_LOG="$TMP_DIR/cast.log"
cat > "$TMP_DIR/bin/cast" <<'EOF'
#!/bin/bash
echo "$*" >> "${CAST_LOG_FILE:?}"
# Real cast takes CHAIN from the environment and rejects "ethereum".
if [[ "$1" == "send" ]] && printenv CHAIN >/dev/null; then
    echo "error: invalid value '$CHAIN' for '--chain <CHAIN>'" >&2
    exit 2
fi
if [[ "$1 $2" == "wallet address" ]]; then
    [[ "${MOCK_SIGNER:-}" != "fail" ]] || exit 1
    # The fixtures' withdrawal address unless a test sends as someone else.
    echo "${MOCK_SIGNER:-0xABABABABABABABABABABABABABABABABABABABAB}"
elif [[ "$1" == "send" ]]; then
    # cast send --async prints only the transaction hash; receipt --json gives status 0x1/0x0.
    if [[ " $* " == *" --async "* ]]; then
        echo "0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef"
    fi
elif [[ "$1" == "receipt" ]]; then
    echo "{\"status\":\"${MOCK_RECEIPT_STATUS:-0x1}\"}"
fi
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
                echo "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"${FEE_HEX-0xde0b6b3a7640000}\"}"
            elif [[ "$*" == */eth/v1/config/spec ]]; then
                echo "{\"data\":{\"SLOTS_PER_EPOCH\":\"32\",\"SHARD_COMMITTEE_PERIOD\":\"256\",\"SECONDS_PER_SLOT\":\"12\"}}"
            elif [[ "$*" == */eth/v1/beacon/headers/head ]]; then
                echo "{\"data\":{\"header\":{\"message\":{\"slot\":\"${HEAD_SLOT:-32000}\"}}}}"
            elif [[ "$*" == */pending_partial_withdrawals ]]; then
                [[ -z "${PENDING_DOWN:-}" ]] || return 22
                echo "{\"data\":[${PENDING:-}]}"
            else
                command curl "$@"
            fi
        }
        '"$*"'
    ' _ "$VM" || out_rc=$?
    return "$out_rc"
}

# 96-hex (48-byte BLS) pubkeys, matching the inventory fixture exactly: index
# 101 -> PK1 (0x00), 102 -> PK2 (0x01), 103 -> PK3 (0x02). The pre-#343 32-byte
# values are rejected by the ^0x[0-9a-f]{96}$ rule and never reach validation.
PK1="0xaaaabbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff00001111"
PK2="0xbbbbccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff000011112222"
PK3="0xccccddddeeeeffff0000111122223333444455556666777788889999aaaabbbbccccddddeeeeffff0000111122223333"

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

# 5b. Only the source validator's withdrawal address can send the request
SUBMIT='AUTO_YES=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; prepare_consolidation_signer() { echo "/tmp/mock-ks.json"; }; cmd_consolidate'
for case in "0x1111111111111111111111111111111111111111|the source validator withdraws to 0xabababababababababababababababababababab" \
    "fail|Could not read the address of that key"; do
    rm -f "$CAST_LOG"
    if OUT=$(MOCK_SIGNER="${case%%|*}" run_vm "0x1" "$SUBMIT" <<< "0xdeadbeef" 2>&1); then
        fail "signer ${case%%|*} sends nothing (expected non-zero)"
    elif echo "$OUT" | grep -q "${case#*|}" && ! grep -q "^send" "$CAST_LOG"; then
        pass "signer ${case%%|*} sends nothing"
    else
        fail "signer ${case%%|*} sends nothing (unexpected output)"
    fi
done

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

# 10. Extra rule branches (mutation guards)
python3 - "$FIXTURE" "$TMP_DIR" <<'PY'
import json, sys, copy
d = json.load(open(sys.argv[1])); t = sys.argv[2]
def out(name, fn):
    c = copy.deepcopy(d)
    for v in c['validators']: fn(v)
    json.dump(c, open(f'{t}/{name}.json', 'w'))
def setcred(idx, cred):
    return lambda v: v['validator'].__setitem__('withdrawal_credentials', cred + '00' * 31) if v['index'] in idx else None
out('self02', setcred(('101',), '0x02'))
out('merge02', setcred(('101', '102'), '0x02'))
out('tgtexit', lambda v: v.__setitem__('status', 'active_exiting') if v['index'] == '102' else None)
out('pending', lambda v: v.__setitem__('status', 'pending_queued') if v['index'] == '101' else None)
out('nostatus', lambda v: v.pop('status', None) if v['index'] == '101' else None)
PY
expect_rej() { # name fixture src tgt pattern
    rm -f "$CAST_LOG"
    if OUT=$(VM_FIXTURE="$2" run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$3"'"; TGT_PUBKEY="'"$4"'"; cmd_consolidate' </dev/null 2>&1); then
        fail "$1"
    elif echo "$OUT" | grep -q "$5" && [[ ! -s "$CAST_LOG" ]]; then pass "$1"; else fail "$1 (unexpected output)"; fi
}
expect_rej "self-consolidation with 0x02 rejected" "$TMP_DIR/self02.json" "$PK1" "$PK1" "Self-consolidation requires 0x01"
expect_rej "non-active target rejected" "$TMP_DIR/tgtexit.json" "$PK1" "$PK2" "Target validator is not active"
expect_rej "pending source rejected" "$TMP_DIR/pending.json" "$PK1" "$PK2" "Source validator is not active"
expect_rej "missing status rejected" "$TMP_DIR/nostatus.json" "$PK1" "$PK2" "Source validator is not active"
if VM_FIXTURE="$TMP_DIR/merge02.json" run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; cmd_consolidate' </dev/null >/dev/null 2>&1; then
    pass "0x02 source merges into 0x02 target"
else
    fail "0x02 source merges into 0x02 target"
fi

# The chain silently ignores a merge from a source that is too young or still
# owes a partial withdrawal; the tool must stop instead of sending it.
MERGE='AUTO_YES=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; prepare_consolidation_signer() { echo "/tmp/mock-ks.json"; }; cmd_consolidate'
expect_stop() { # name pattern env...
    local name="$1" pattern="$2"; shift 2
    rm -f "$CAST_LOG"
    if OUT=$(for kv in "$@"; do export "${kv?}"; done; run_vm "0x1" "$MERGE" <<< "0xdeadbeef" 2>&1); then
        fail "$name (expected non-zero)"
    elif echo "$OUT" | grep -q "$pattern" && ! grep -q "^send" "$CAST_LOG" 2>/dev/null; then
        pass "$name"
    else
        fail "$name (unexpected output)"
    fi
}
# epoch 999: one short of activation 744 + 256
expect_stop "source one epoch too young sends nothing" "can be merged from epoch 1000, about 0.1 hours" HEAD_SLOT=31999
expect_stop "source with a pending partial withdrawal sends nothing" "pending partial withdrawal" 'PENDING={"validator_index":"101","amount":"1","withdrawable_epoch":"9"}'
expect_stop "unreadable beacon data sends nothing" "Could not ask the beacon node" PENDING_DOWN=1
expect_stop "contract with no code (fee query returns 0x) sends nothing" "invalid consolidation fee" FEE_HEX=0x
if HEAD_SLOT=31999 run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK1"'"; cmd_consolidate' </dev/null >/dev/null 2>&1; then
    pass "a young validator can still switch itself to 0x02"
else
    fail "a young validator can still switch itself to 0x02"
fi
# The configured network must be the node's: the predeploy address is the same
# everywhere, so it cannot tell them apart.
DRY='CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; cmd_consolidate'
OTHER='CONSOLIDATION_CHAIN=hoodi; CONSOLIDATION_CONTRACT=0x0000BBdDc7CE488642fb579F8B00f3a590007251; '
if run_vm "0x88bb0" "$OTHER$DRY" </dev/null >/dev/null 2>&1; then
    pass "another network with the predeploy address is accepted"
else
    fail "another network with the predeploy address is accepted"
fi
if OUT=$(run_vm "0x1" "$OTHER$DRY" </dev/null 2>&1); then
    fail "another network configured on a mainnet node is rejected"
elif echo "$OUT" | grep -q "the execution layer is mainnet"; then
    pass "another network configured on a mainnet node is rejected"
else
    fail "another network configured on a mainnet node is rejected (unexpected msg)"
fi

# 11/12. RPC-supplied chainId and fee hex must be treated as data, not Python source
cat > "$TMP_DIR/inject_curl.py" <<'PYINJECT'
import json, os, sys
arg = " ".join(sys.argv[1:])
malicious = "eth_call" in arg or ("eth_chainId" in arg and os.environ.get("INJECT_CHAIN") == "1")
payload = "0x1' + str(__import__('os').system('touch " + os.environ["MARKER"] + "')) + '0x1" if malicious else "0x1"
print(json.dumps({"jsonrpc": "2.0", "id": 1, "result": payload}))
PYINJECT
for mode in chain fee; do
    MARKER="$TMP_DIR/injected_$mode"
    rm -f "$MARKER"
    inject_chain=""; [[ "$mode" == chain ]] && inject_chain=1
    OUT=$(PATH="$TMP_DIR/bin:$PATH" CAST_LOG_FILE="$CAST_LOG" FIXTURE="$FIXTURE" MARKER="$MARKER" INJECT_CHAIN="$inject_chain" MOCK_CURL="$TMP_DIR/inject_curl.py" bash -c '
        source "$1"
        load_local_validators() { cp "$FIXTURE" "$1"; }
        print_local_validators() { :; }
        curl() { python3 "$MOCK_CURL" "$@"; }
        CONSOLIDATE_DRY_RUN=true SRC_PUBKEY="'"$PK1"'" TGT_PUBKEY="'"$PK2"'" cmd_consolidate
    ' _ "$VM" 2>&1) || true
    if [[ ! -e "$MARKER" ]] && echo "$OUT" | grep -qE "invalid (chainId|consolidation fee)"; then
        pass "malicious RPC $mode hex cannot execute code"
    else
        fail "malicious RPC $mode hex cannot execute code"
    fi
done

# 13. prepare_consolidation_signer drives cast's tty-only interactive import and
# finds the suffixless keystore file written by current cast releases.
TTY_BIN="$TMP_DIR/tty-bin"
mkdir -p "$TTY_BIN"
cat > "$TTY_BIN/cast" <<'EOF'
#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == "wallet" && "${2:-}" == "import" ]]; then
    # Match real cast behavior: --interactive reads /dev/tty, not piped stdin.
    if ! exec </dev/tty 2>/dev/null; then
        exit 97
    fi
    printf 'Enter private key:'
    IFS= read -r _imported_key
    printf 'Enter password: '
    IFS= read -r _imported_password
    shift 2
    keystore_dir=""
    account=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --keystore-dir)
                shift
                keystore_dir="$1"
                ;;
            --interactive)
                ;;
            *)
                account="$1"
                ;;
        esac
        shift
    done
    printf '{"crypto":{}}\n' > "$keystore_dir/$account"
    exit 0
fi
echo "$*" >> "${CAST_LOG_FILE:?}"
EOF
chmod +x "$TTY_BIN/cast"
SIGNER_DIR="$TMP_DIR/signer-ks"
mkdir -p "$SIGNER_DIR"
TEST_PRIVKEY="59c6995e998f97a5a0044966f094538e3dae6d7a2d4f42d7b622c9f8d25a5a5a"
set +e
SIGNER_OUT=$(PATH="$TTY_BIN:$PATH" CAST_LOG_FILE="$CAST_LOG" bash -c '
    source "$1"
    prepare_consolidation_signer "$2" "$3" "$3/password.txt"
' _ "$VM" "$TEST_PRIVKEY" "$SIGNER_DIR" 2>"$TMP_DIR/signer.err")
SIGNER_RC=$?
set -e
if [[ $SIGNER_RC -eq 0 && -n "$SIGNER_OUT" && -f "$SIGNER_OUT" && "$SIGNER_OUT" != *.json     && -s "$SIGNER_DIR/password.txt" ]]     && ! grep -q "$TEST_PRIVKEY" "$TMP_DIR/signer.err"     && [[ "$SIGNER_OUT" != *"$TEST_PRIVKEY"* ]]; then
    pass "signer import uses a pty and finds suffixless cast keystore"
else
    fail "signer import uses a pty and finds suffixless cast keystore"
fi

# 14. Dry-run prints the EIP-7251 transaction fields (From/To/Value/Data)
rm -f "$CAST_LOG"
OUT=$(run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; cmd_consolidate' </dev/null 2>&1)
if echo "$OUT" | grep -q "From : 0xabababababababababababababababababababab" \
   && echo "$OUT" | grep -q "To   : 0x0000BBdDc7CE488642fb579F8B00f3a590007251" \
   && echo "$OUT" | grep -q "Value: 1000000000000000000 wei (1.000000000000000000 ETH)" \
   && echo "$OUT" | grep -q "Data : 0x" \
   && echo "$OUT" | grep -q "send these from your own wallet" \
   && echo "$OUT" | grep -q "The fee changes block by block; a value too low for the current fee reverts the transaction." \
   && [[ ! -s "$CAST_LOG" ]]; then
    pass "dry-run prints From/To/Value/Data for a wallet signer"
else
    fail "dry-run prints From/To/Value/Data for a wallet signer"
fi

# 15. A merge whose withdrawal addresses differ shows both and asks for confirmation
python3 - "$FIXTURE" "$TMP_DIR/fixture_diff_addr.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for v in d['validators']:
    if v.get('index') == '102':
        v['validator']['withdrawal_credentials'] = '0x02' + '00' * 11 + 'cd' * 20
json.dump(d, open(sys.argv[2], 'w'))
PY
rm -f "$CAST_LOG"
OUT=$(VM_FIXTURE="$TMP_DIR/fixture_diff_addr.json" run_vm "0x1" 'SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; cmd_consolidate' </dev/null 2>&1)
if echo "$OUT" | grep -q "Withdrawal addresses differ" \
   && echo "$OUT" | grep -q "Source withdrawal: 0xabababababababababababababababababababab" \
   && echo "$OUT" | grep -q "Target withdrawal: 0xcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd" \
   && echo "$OUT" | grep -q "Aborted." \
   && [[ ! -s "$CAST_LOG" ]]; then
    pass "merge with differing withdrawal addresses asks for confirmation"
else
    fail "merge with differing withdrawal addresses asks for confirmation"
fi

# 15b. --yes still shows differing addresses, then sends without asking
rm -f "$CAST_LOG"
OUT=$(VM_FIXTURE="$TMP_DIR/fixture_diff_addr.json" run_vm "0x1" 'AUTO_YES=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; prepare_consolidation_signer() { echo "/tmp/mock-ks.json"; }; cmd_consolidate' <<< "0xdeadbeef" 2>&1) || true
if echo "$OUT" | grep -q "Withdrawal addresses differ" \
   && echo "$OUT" | grep -q "succeeded. The beacon chain processes the request later"; then
    pass "--yes merge with differing withdrawal addresses still sends"
else
    fail "--yes merge with differing withdrawal addresses still sends"
fi

# 16. A reverted consolidation transaction is reported as failure
rm -f "$CAST_LOG"
OUT=$(MOCK_RECEIPT_STATUS=0x0 run_vm "0x1" 'AUTO_YES=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; confirm_destructive() { return 0; }; prepare_consolidation_signer() { echo "/tmp/mock-ks.json"; }; cmd_consolidate' <<< "0xdeadbeef" 2>&1) || true
if echo "$OUT" | grep -q "reverted, so no request was made" \
   && ! echo "$OUT" | grep -q "succeeded"; then
    pass "reverted consolidation transaction is reported as failure"
else
    fail "reverted consolidation transaction is reported as failure"
fi

rm -f "$CAST_LOG"
OUT=$(run_vm "0x1" 'AUTO_YES=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK2"'"; confirm_destructive() { return 0; }; prepare_consolidation_signer() { echo "/tmp/mock-ks.json"; }; cmd_consolidate' <<< "0xdeadbeef" 2>&1) || true
if echo "$OUT" | grep -q "succeeded. The beacon chain processes the request later"; then
    pass "successful consolidation receipt is reported as success"
else
    fail "successful consolidation receipt is reported as success"
fi

# 17. Self-consolidation does not claim the source validator exits
rm -f "$CAST_LOG"
OUT=$(run_vm "0x1" 'CONSOLIDATE_DRY_RUN=true; SRC_PUBKEY="'"$PK1"'"; TGT_PUBKEY="'"$PK1"'"; cmd_consolidate' </dev/null 2>&1)
if echo "$OUT" | grep -q "Self-consolidation:" \
   && ! echo "$OUT" | grep -q "Consolidation permanently exits the source validator" \
   && echo "$OUT" | grep -q "After a merge, the source validator exits automatically."; then
    pass "self-consolidation wording separates switch from merge"
else
    fail "self-consolidation wording separates switch from merge"
fi

echo "CONSOL: $PASS pass $FAIL fail"
[[ "$FAIL" -eq 0 ]]
