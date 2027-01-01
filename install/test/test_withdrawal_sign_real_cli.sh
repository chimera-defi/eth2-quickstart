#!/bin/bash
# --generate, and the 0x01 creation helper's flag, against the real
# ethstaker-deposit-cli release, with the public test mnemonic. Downloads the binary (checked against the pinned
# sha256) unless DEPOSIT_CLI_BIN points at one. linux-x86_64 only.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

CLI_NAME="ethstaker_deposit-cli-f5bb1fa-linux-amd64"
CLI_URL="https://github.com/ethstaker/ethstaker-deposit-cli/releases/download/v1.4.0/$CLI_NAME.tar.gz"
CLI_SHA256="f4cf3a7144df4483530ac6f9d0748d6f606b1855cf0e4c0fe5272e94c2911d95"

if [[ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]]; then
    echo "SKIP: the pinned deposit CLI build is linux-x86_64"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
if [[ -n "${DEPOSIT_CLI_BIN:-}" ]]; then
    ln -s "$DEPOSIT_CLI_BIN" "$WORK/bin/deposit"
else
    curl -fsSL --retry 3 -o "$WORK/$CLI_NAME.tar.gz" "$CLI_URL"
    echo "$CLI_SHA256  $WORK/$CLI_NAME.tar.gz" | sha256sum -c -
    tar -xzf "$WORK/$CLI_NAME.tar.gz" -C "$WORK"
    ln -s "$WORK/$CLI_NAME/deposit" "$WORK/bin/deposit"
fi
export PATH="$WORK/bin:$PATH"

# The public BIP-39 test mnemonic and its 0x00 credentials for key numbers 0-2.
WORDS="abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
ADDRESS="0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
python3 - "$WORK/validators.json" <<'PYEOF'
import json, sys
creds = [
    '0x00eca1f12f398e3ceef109f5f76d8e99f9105e800a90390f1a18895919fd4b3b',
    '0x00477335d95376155e8f46b2fc1f227335fed21c702c9b457306c68b147333d2',
    '0x0057fed9b3b63406002997bed57087aa1cc1a86ed2ff73ad4d331232bb32ec53',
]
rows = [{'index': str(100 + n), 'balance': '32000000000', 'status': 'active_ongoing',
         'validator': {'pubkey': '0x' + '%02x' % n * 48, 'withdrawal_credentials': cred,
                       'effective_balance': '32000000000'}} for n, cred in enumerate(creds)]
with open(sys.argv[1], 'w') as fh:
    json.dump({'client': 'prysm', 'beacon_url': 'http://127.0.0.1:9', 'beacon_query_status': 'ok',
               'validators': rows}, fh)
PYEOF

# sign <out-dir> <mnemonic> [helper options...]; combined output in $SIGN_OUTPUT.
sign() {
    local out="$1" words="$2"
    shift 2
    ( umask 077; printf '%s\n' "$words" > "$WORK/mnemonic.txt" )
    SIGN_RC=0
    SIGN_OUTPUT="$("$PROJECT_ROOT/install/utils/validator_withdrawal_changes.sh" \
        --validators-json "$WORK/validators.json" --generate --chain hoodi \
        --withdrawal-address "$ADDRESS" --mnemonic-file "$WORK/mnemonic.txt" \
        --out-dir "$out" --deposit-tool deposit "$@" 2>&1)" || SIGN_RC=$?
    printf '%s\n' "$SIGN_OUTPUT"
}

no_words() {
    if printf '%s\n' "$SIGN_OUTPUT" | grep -qwE 'abandon|zoo'; then
        echo "mnemonic words reached the output"
        return 1
    fi
}

nothing_signed() {
    [[ $SIGN_RC -ne 0 ]]
    [[ -z "$(find "$1" -name '*.json' -print 2>/dev/null)" ]]
    no_words
}

# shellcheck disable=SC2317
test_signs_the_selected_validators() {
    sign "$WORK/all" "$WORDS" --force-online
    [[ $SIGN_RC -eq 0 ]]
    no_words
    python3 - "$WORK/all" "$ADDRESS" <<'PYEOF'
import glob, json, sys
files = glob.glob(sys.argv[1] + '/*.json')
assert len(files) == 1, files
records = json.load(open(files[0]))
assert [r['message']['validator_index'] for r in records] == ['100', '101', '102'], records
assert all(r['message']['to_execution_address'] == sys.argv[2].lower() for r in records)
assert all(len(r['signature']) == 194 for r in records)
PYEOF
}

# shellcheck disable=SC2317
test_signs_one_validator_at_its_key_number() {
    unset TERM
    sign "$WORK/one" "$WORDS" --force-online --validator-index 102 --key-index 2
    [[ $SIGN_RC -eq 0 ]]
    no_words
    grep -q '"validator_index": "102"' "$WORK"/one/*.json
}

# shellcheck disable=SC2317
test_wrong_key_number_signs_nothing() {
    sign "$WORK/badkey" "$WORDS" --force-online --key-index 7
    nothing_signed "$WORK/badkey"
    printf '%s\n' "$SIGN_OUTPUT" | grep -q "wrong mnemonic, or wrong --key-index"
}

# shellcheck disable=SC2317
test_other_mnemonic_signs_nothing() {
    sign "$WORK/other" "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo wrong" --force-online
    nothing_signed "$WORK/other"
    printf '%s\n' "$SIGN_OUTPUT" | grep -q "wrong mnemonic, or wrong --key-index"
}

# shellcheck disable=SC2317
test_invalid_mnemonic_signs_nothing() {
    sign "$WORK/invalid" "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon" --force-online
    nothing_signed "$WORK/invalid"
    printf '%s\n' "$SIGN_OUTPUT" | grep -q "rejected the mnemonic"
}

# shellcheck disable=SC2317
test_untypable_address_signs_nothing() {
    local bad
    # All lower case (no checksum to catch a typo), a wrong checksum, and zero.
    for bad in "${ADDRESS,,}" "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAeD" \
        "0x0000000000000000000000000000000000000000"; do
        sign "$WORK/badaddr" "$WORDS" --force-online --withdrawal-address "$bad"
        nothing_signed "$WORK/badaddr"
        printf '%s\n' "$SIGN_OUTPUT" | grep -qE "no EIP-55 checksum|incorrect EIP-55 checksum|zero address"
    done
}

# On a connected machine the real CLI stops at its own warning before it asks
# for the mnemonic; the helper must stop there too. A stand-in ip(8) gets past
# the helper's route check. Needs DNS, so it is skipped without a network.
# shellcheck disable=SC2317
test_connected_machine_stops_before_the_words() {
    printf '#!/bin/bash\nexit 0\n' > "$WORK/bin/ip"
    chmod +x "$WORK/bin/ip"
    sign "$WORK/connected" "$WORDS"
    rm -f "$WORK/bin/ip"
    nothing_signed "$WORK/connected"
    printf '%s\n' "$SIGN_OUTPUT" | grep -q "found an internet connection"
}

# The flag the 0x01 creation helper picks for this release must give 0x01; the
# release's own default is 0x02.
# shellcheck disable=SC2317
test_create_helper_flag_makes_0x01() {
    local flag prefix
    flag="$(
        # shellcheck disable=SC2034
        ROOT_DIR="$PROJECT_ROOT"
        # shellcheck source=../utils/validator_create_common.sh
        source "$PROJECT_ROOT/install/utils/validator_create_common.sh"
        # shellcheck disable=SC2034
        MODE="existing-mnemonic"
        regular_withdrawal_flag deposit
    )"
    [[ "$flag" == "--regular_withdrawal" ]]
    mkdir -p "$WORK/create"
    deposit --language english --non_interactive existing-mnemonic "$flag" \
        --mnemonic "$WORDS" --validator_start_index 0 --num_validators 1 --chain hoodi \
        --keystore_password "public-test-password-1277" --withdrawal_address "$ADDRESS" \
        --folder "$WORK/create" </dev/null >/dev/null
    prefix="$(python3 -c 'import glob, json, sys
print(json.load(open(glob.glob(sys.argv[1] + "/**/deposit_data*.json", recursive=True)[0]))[0]["withdrawal_credentials"][:2])' "$WORK/create")"
    [[ "$prefix" == "01" ]]
}

run_test "the 0x01 creation helper's flag makes a 0x01 validator" test_create_helper_flag_makes_0x01
run_test "signs every selected validator and shows no words" test_signs_the_selected_validators
run_test "signs one validator at its key number" test_signs_one_validator_at_its_key_number
run_test "wrong key number signs nothing" test_wrong_key_number_signs_nothing
run_test "another mnemonic signs nothing" test_other_mnemonic_signs_nothing
run_test "invalid mnemonic signs nothing" test_invalid_mnemonic_signs_nothing
run_test "lower-case, mistyped or zero address signs nothing" test_untypable_address_signs_nothing
if python3 -c 'import socket; socket.setdefaulttimeout(2); socket.getaddrinfo("icann.org", 80)' 2>/dev/null; then
    run_test "connected machine stops before the words are sent" test_connected_machine_stops_before_the_words
fi

print_summary
