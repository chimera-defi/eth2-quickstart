#!/bin/bash
# Tests for "credentials upgrade" (install/utils/validator_upgrade.sh) and the
# signer choice of validator_manage.sh --consolidate. cast, curl and sleep are
# mocks on PATH; the mock chain is a file holding the withdrawal credentials,
# and each mock sleep moves it one step along a queue.

# The conditions given to check are single-quoted on purpose: it evals them.
# shellcheck disable=SC2016

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ETH2QS="$ROOT_DIR/scripts/eth2qs.sh"

export USE_MOCKS=true
TMP_DIR="$(mktemp -d)"
# shellcheck disable=SC2064
trap "rm -rf '$TMP_DIR'" EXIT
export STATE="$TMP_DIR/state"
mkdir -p "$TMP_DIR/bin" "$STATE" "$TMP_DIR/changes"

ADDR="0xABABABABABABABABABABABABABABABABABABABAB"
OTHER="0xCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCDCD"
C00="0x00$(printf 'aa%.0s' {1..31})"
C01="0x010000000000000000000000$(printf 'ab%.0s' {1..20})"
C02="0x020000000000000000000000$(printf 'ab%.0s' {1..20})"
C01_OTHER="0x010000000000000000000000$(printf 'cd%.0s' {1..20})"
PK="0x$(printf 'a1%.0s' {1..48})"
export PK ADDR

cat > "$TMP_DIR/bin/sleep" <<'EOF'
#!/bin/bash
[[ -s "$STATE/queue" ]] || exit 0
head -n 1 "$STATE/queue" > "$STATE/cred"
sed -i 1d "$STATE/queue"
EOF

cat > "$TMP_DIR/bin/curl" <<'EOF'
#!/bin/bash
args="$*"
case "$args" in
    *eth_chainId*) echo '{"result":"0x1"}' ;;
    *eth_call*) echo '{"result":"0xde0b6b3a7640000"}' ;;
    */states/head/validators/*)
        printf '{"data":{"index":"101","balance":"%s","status":"active_ongoing","validator":{"pubkey":"%s","withdrawal_credentials":"%s","activation_epoch":"1"}}}\n' \
            "${BALANCE:-33000000000}" "$PK" "$(cat "$STATE/cred")" ;;
    *"-X POST"*bls_to_execution_changes*)
        echo posted >> "$STATE/posts"
        printf '200' ;;
    */pool/bls_to_execution_changes)
        if [[ -n "${PENDING_ADDR:-}" ]]; then
            printf '{"data":[{"message":{"validator_index":"101","to_execution_address":"%s"}}]}\n' "$PENDING_ADDR"
        else
            echo '{"data":[]}'
        fi ;;
    */node/syncing) printf '{"data":{"is_syncing":%s}}\n' "${SYNCING:-false}" ;;
    *) exit 22 ;;
esac
EOF

cat > "$TMP_DIR/bin/cast" <<'EOF'
#!/bin/bash
case "$1 ${2:-}" in
    "wallet import")
        exec < /dev/tty
        printf 'Enter private key:'; read -r _
        printf 'Enter password: '; read -r _
        shift 2
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --keystore-dir) dir="$2"; shift ;;
                --interactive) ;;
                *) name="$1" ;;
            esac
            shift
        done
        echo '{}' > "$dir/$name" ;;
    "wallet address")
        echo "$*" >> "$STATE/cast.log"
        if [[ " $* " == *" --keystore "* ]]; then echo "$ADDR"; exit 0; fi
        if [[ -n "${NO_DEVICE:-}" ]]; then echo "mock: device locked" >&2; exit 1; fi
        if [[ "${*: -1}" == "${MATCH_INDEX:-0}" ]]; then echo "$ADDR"; else echo "0x1111111111111111111111111111111111111111"; fi ;;
    "to-checksum "*) if [[ "${2,,}" == "${ADDR,,}" ]]; then echo "$ADDR"; else echo "$2"; fi ;;
    "send "*)
        echo "$*" >> "$STATE/cast.log"
        while [[ $# -gt 0 ]]; do
            [[ "$1" != "--keystore" ]] || echo "$2" > "$STATE/keystore"
            shift
        done
        echo "0x$(printf '12%.0s' {1..32})" ;;
    "receipt "*)
        if [[ -f "$STATE/keystore" && -e "$(cat "$STATE/keystore")" ]]; then echo kept > "$STATE/keystore_kept"; fi
        echo "{\"status\":\"${RECEIPT:-0x1}\"}" ;;
esac
EOF
chmod +x "$TMP_DIR/bin/"*

# A signed change folder as change-prepare leaves it.
python3 - "$TMP_DIR/changes" "$C00" "$ADDR" <<'PY'
import json, sys
folder, cred, address = sys.argv[1:4]
name = 'bls_to_execution_change-1.json'
json.dump([{"message": {"validator_index": "101", "to_execution_address": address.lower()}}],
          open(f'{folder}/{name}', 'w'))
json.dump({"chain": "mainnet", "selector": "0x00", "validator_indices": "101",
           "withdrawal_credentials": cred, "withdrawal_address": address, "expected_files": [name]},
          open(f'{folder}/.eth2qs-withdrawal-manifest', 'w'))
PY

PASS=0 FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; printf '%s\n' "$OUT" | tail -n 15; }

chain() { # current [next...]
    rm -f "$STATE"/*
    echo "$1" > "$STATE/cred"
    shift
    : > "$STATE/queue"
    [[ $# -eq 0 ]] || printf '%s\n' "$@" > "$STATE/queue"
    : > "$STATE/cast.log"
}

# run <stdin> [upgrade args...]; sets OUT and RC.
run() {
    local input="$1"
    shift
    RC=0
    OUT=$(printf '%b' "$input" | PATH="$TMP_DIR/bin:$PATH" "$ETH2QS" credentials upgrade \
        --validator-index 101 --beacon-url http://mock-cl --el-rpc http://mock-el "$@" 2>&1) || RC=$?
}

has() { grep -qF -- "$1" <<< "$OUT"; }
sent() { grep -q '^send' "$STATE/cast.log"; }
check() { # name expected_rc [condition...]
    local name="$1" rc="$2" condition
    shift 2
    if [[ "$RC" -ne "$rc" ]]; then fail "$name (exit $RC, want $rc)"; return; fi
    for condition in "$@"; do
        eval "$condition" || { fail "$name ($condition)"; return; }
    done
    pass "$name"
}

# --- 0x00 ---
# The command writes it in the repository root; keep one a user already has.
INVENTORY="$ROOT_DIR/withdrawal-inventory-101.json"
if [[ -e "$INVENTORY" ]]; then mv "$INVENTORY" "$TMP_DIR/inventory.bak"; fi
# shellcheck disable=SC2064
trap "rm -f '$INVENTORY'; [[ ! -e '$TMP_DIR/inventory.bak' ]] || mv '$TMP_DIR/inventory.bak' '$INVENTORY'; rm -rf '$TMP_DIR'" EXIT

chain "$C00"
run "" --withdrawal-address "$ADDR"
check "0x00 without a signed change prints the offline steps" 3 \
    'grep -q "\"index\": \"101\"" "$INVENTORY"' \
    'has "credentials change-prepare --validators-json withdrawal-inventory-101.json --validator-index 101"' \
    'has "--key-index <N>"' 'has "--changes-dir changes-101"' \
    'has "upgrade --validator-index 101 --beacon-url http://mock-cl --el-rpc http://mock-el --withdrawal-address $ADDR --changes-dir changes-101"' \
    'has "Validator 101: credentials 0x00, withdrawal address none, status active_ongoing, balance 33.000000 ETH"' \
    '! sent'

chain "$C00"
run ""
check "0x00 needs --withdrawal-address" 1 'has "--withdrawal-address is required"'

chain "$C00"
run "" --withdrawal-address "${ADDR,,}"
check "an address without its checksum is refused while 0x00" 1 'has "no EIP-55 checksum"' '! has "change-prepare"'

chain "$C00"
run "" --withdrawal-address "$ADDR" --changes-dir "$TMP_DIR/changes" --yes --wait-minutes 0 --own-wallet
check "0x02 is not offered while the chain still reads 0x00" 3 \
    '[[ -s "$STATE/posts" ]]' '! has "Upgrade account"' '! has "Calldata"' '! sent'

chain "$C00"
run "n\n" --withdrawal-address "$ADDR" --changes-dir "$TMP_DIR/changes"
check "declined submit does not poll" 3 'has "Nothing was submitted"' '[[ ! -e "$STATE/posts" ]]' '! has "Waiting up to"'

chain "$C00" "$C01" "$C02"
run "" --withdrawal-address "$ADDR" --changes-dir "$TMP_DIR/changes" --yes --own-wallet
check "one run goes 0x00 -> 0x01 -> 0x02" 0 '[[ -s "$STATE/posts" ]]' 'has "Upgrade account"' \
    'has "credentials 0x02"' '! sent'

chain "$C00" "$C01_OTHER"
run "" --withdrawal-address "$ADDR" --changes-dir "$TMP_DIR/changes" --yes --own-wallet
check "another address on chain after submit is an error" 1 'has "ADDRESS MISMATCH"' '! has "Upgrade account"'

chain "$C00" "$C01"
PENDING_ADDR="${ADDR,,}" run "" --withdrawal-address "$ADDR" --to 0x01
check "pending change with the same address is only waited for" 0 'has "already waiting"' '[[ ! -e "$STATE/posts" ]]'

chain "$C00"
PENDING_ADDR="$OTHER" run "" --withdrawal-address "$ADDR" --changes-dir "$TMP_DIR/changes" --yes
check "pending change with another address is an error" 1 'has "ADDRESS MISMATCH"' '[[ ! -e "$STATE/posts" ]]'

# --- 0x01 and 0x02 ---
chain "$C01"
run "" --to 0x01
check "--to 0x01 stops at 0x01" 0 '! has "Calldata"'

chain "$C01"
run "" --withdrawal-address "$OTHER" --own-wallet
check "address that differs from the chain is an error" 1 'has "ADDRESS MISMATCH"' '! sent'

chain "$C02"
run ""
check "0x02 is already done" 0 'has "credentials 0x02"' '! sent'

chain "$C01" "$C02"
run "" --own-wallet
check "own wallet resumes from 0x01, sends nothing and sees 0x02" 0 '! sent' \
    '[[ ! -s "$STATE/cast.log" ]]' 'has "validator-actions"' 'has "--ledger --rpc-url <YOUR_MAINNET_RPC>"' \
    'has "1.000000 ETH (everything above 32)"' 'has "not paid to your wallet"' '! has "cast wallet import"'

chain "$C01"
run "" --own-wallet --wait-minutes 1
check "own wallet times out with exit 3" 3 'has "Rerunning checks again"' 'has "credentials 0x01"'

chain "$C01" "$C02"
MATCH_INDEX=2 run "yes\n" --ledger
check "--ledger finds account 2 and sends with it" 0 \
    'grep -q "^send .*--ledger --mnemonic-index 2 --from ${ADDR,,}" "$STATE/cast.log"' \
    'has "Cannot be undone: 0x02 never returns to 0x01"' 'has "blind signing"' \
    'has "(everything above 32)"' '! has "cast wallet import"'

chain "$C01"
MATCH_INDEX=99 run "yes\n" --trezor
check "no matching hardware account sends nothing" 1 'has "${ADDR,,}"' 'has "--hd-path"' '! sent'

chain "$C01"
NO_DEVICE=1 run "yes\n" --ledger
check "no device sends nothing" 1 'has "mock: device locked"' \
    'has "unlock the device and open the Ethereum app"' 'has "--own-wallet"' '! sent'

chain "$C01" "$C02"
run "yes\n0xdeadbeef\n"
check "non-terminal stdin still pastes a key" 0 'grep -q "^send .*--keystore" "$STATE/cast.log"' \
    '[[ -s "$STATE/keystore" && ! -e "$STATE/keystore_kept" ]]' 'has "cast wallet import"'

chain "$C01"
run "no\n" --yes
check "--yes does not confirm the switch" 3 'has "Aborted"' '! sent'

chain "$C01"
RECEIPT=0x0 run "yes\n" --ledger
check "reverted switch is an error" 1 'has "reverted"'

chain "$C01"
run "yes\n" --ledger --wait-minutes 0
check "sent but not seen yet says to rerun with --own-wallet" 3 'sent' \
    'has "0x$(printf "12%.0s" {1..32}) was already sent"' 'has "--own-wallet (it only waits)"' \
    'has "Sent 0x$(printf "12%.0s" {1..32}). Do not send it again"'

chain "$C01"
SYNCING=true run "yes\n" --ledger
check "a syncing beacon node sends nothing" 1 'has "still syncing"' '! sent'

chain "$C01"
# shellcheck disable=SC2034 # read by the eval in check
before=$(find /tmp -maxdepth 1 -name 'vup_*' | wc -l)
run "no\n"
check "the work folder is removed after cmd_consolidate takes the trap" 3 \
    '[[ $(find /tmp -maxdepth 1 -name "vup_*" | wc -l) -eq $before ]]'

chain "$C01"
run "" --ledger --trezor
check "two signers are refused" 1 'has "Choose only one"'
run "" --own-wallet --hd-path "m/44'/60'/0'/0/0"
check "--hd-path needs a hardware signer" 1 'has "need --ledger or --trezor"'

echo "UPGRADE: $PASS pass $FAIL fail"
[[ "$FAIL" -eq 0 ]]
