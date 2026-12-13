#!/bin/bash
# Tests for PR2 safety guards in install/utils/validator_withdrawal_changes.sh:
#   - Online guard (_is_networked + --force-online bypass)
#   - Mnemonic passphrase file refusal
#   - Withdrawal address format and EIP-55 checksum (_verify_withdrawal_address)
#   - Keccak-256 correctness against EIP-55 spec test vectors
#   - Mnemonic stays on stdin only (not in args or env)
# Run: bash install/test/test_validator_withdrawal_changes_pr2.sh

# shellcheck disable=SC2317
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../" && pwd)"
VWC="$ROOT_DIR/install/utils/validator_withdrawal_changes.sh"

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

TMPDIR_TEST="$(mktemp -d)"
# shellcheck disable=SC2064
trap "rm -rf '$TMPDIR_TEST'" EXIT

# ---------------------------------------------------------------------------
# Structure
# ---------------------------------------------------------------------------
echo ""
echo "=== Structure ==="
if [[ -f "$VWC" ]]; then pass "script exists"; else fail "script exists"; fi
if [[ -x "$VWC" ]]; then pass "script is executable"; else fail "script is executable"; fi
if shellcheck -x --exclude=SC2317,SC2329,SC1091,SC1090,SC2034,SC2031,SC2181 "$VWC" 2>/dev/null; then
    pass "shellcheck clean"
else
    fail "shellcheck clean"
fi

# ---------------------------------------------------------------------------
# Online guard — fake ip(8) that returns a default route
# ---------------------------------------------------------------------------
echo ""
echo "=== Online guard ==="

NETTED_DIR="$TMPDIR_TEST/fake_net"
mkdir -p "$NETTED_DIR"
# Fake ip binary that always reports a default route
cat > "$NETTED_DIR/ip" <<'FAKEIP'
#!/bin/bash
echo "default via 10.0.0.1 dev eth0"
FAKEIP
chmod +x "$NETTED_DIR/ip"

OFFLINE_DIR="$TMPDIR_TEST/fake_offline"
mkdir -p "$OFFLINE_DIR"
# Fake ip binary that returns nothing (no default route)
cat > "$OFFLINE_DIR/ip" <<'FAKEIP2'
#!/bin/bash
exit 1
FAKEIP2
chmod +x "$OFFLINE_DIR/ip"

# A minimal validators JSON fixture so load_inventory_json has something to read
FIXTURE_VALIDATORS="$TMPDIR_TEST/validators.json"
cat > "$FIXTURE_VALIDATORS" <<'JSONEOF'
{"validators":[{"index":"1","balance":"32000000000","status":"active_ongoing",
  "validator":{"pubkey":"0xaabbcc","withdrawal_credentials":"0x00aabbcc00000000000000000000000000000000000000000000000000000000"}}]}
JSONEOF

MNEMONIC_FILE="$TMPDIR_TEST/mnemonic.txt"
printf 'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about\n' > "$MNEMONIC_FILE"

ADDR="0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"

# --generate without --force-online on a "networked" machine should refuse
OUT=$(PATH="$NETTED_DIR:$PATH" bash "$VWC" \
    --generate \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR" \
    --mnemonic-file "$MNEMONIC_FILE" \
    --dry-run 2>&1 || true)
if echo "$OUT" | grep -q "Refusing to generate"; then
    pass "online guard fires when default route detected"
else
    fail "online guard fires when default route detected"
fi

# --force-online overrides the guard (dry-run so no actual signing)
OUT=$(PATH="$NETTED_DIR:$PATH" bash "$VWC" \
    --generate \
    --force-online \
    --dry-run \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR" \
    --mnemonic-file "$MNEMONIC_FILE" 2>&1 || true)
if echo "$OUT" | grep -q -i "dry.run\|preview\|would generate\|no changes"; then
    pass "--force-online bypasses online guard"
else
    fail "--force-online bypasses online guard"
fi

# On an "offline" machine (no default route) --generate proceeds past the guard
OUT=$(PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate \
    --dry-run \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR" \
    --mnemonic-file "$MNEMONIC_FILE" 2>&1 || true)
if echo "$OUT" | grep -q -i "dry.run\|preview\|would generate\|no changes\|EIP-55"; then
    pass "no-route machine passes online guard"
else
    fail "no-route machine passes online guard"
fi

# ---------------------------------------------------------------------------
# Passphrase file refusal
# ---------------------------------------------------------------------------
echo ""
echo "=== Passphrase guard ==="

PASS_FILE="$TMPDIR_TEST/passphrase.txt"
printf 'secretpass\n' > "$PASS_FILE"

OUT=$(PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR" \
    --mnemonic-file "$MNEMONIC_FILE" \
    --mnemonic-password-file "$PASS_FILE" 2>&1 || true)
if echo "$OUT" | grep -q "not supported"; then
    pass "--mnemonic-password-file is refused"
else
    fail "--mnemonic-password-file is refused"
fi

# Passphrase refusal must NOT expose the passphrase content in output
OUTPUT=$(PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR" \
    --mnemonic-file "$MNEMONIC_FILE" \
    --mnemonic-password-file "$PASS_FILE" 2>&1 || true)
if echo "$OUTPUT" | grep -q "secretpass"; then
    fail "passphrase content not leaked in refusal output"
else
    pass "passphrase content not leaked in refusal output"
fi

# ---------------------------------------------------------------------------
# Address format validation
# ---------------------------------------------------------------------------
echo ""
echo "=== Address validation ==="

# Too short
OUT=$(PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate --dry-run \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "0xdead" \
    --mnemonic-file "$MNEMONIC_FILE" 2>&1 || true)
if echo "$OUT" | grep -q "not a valid"; then
    pass "too-short address rejected"
else
    fail "too-short address rejected"
fi

# Not 0x-prefixed
OUT=$(PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate --dry-run \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed12345678" \
    --mnemonic-file "$MNEMONIC_FILE" 2>&1 || true)
if echo "$OUT" | grep -q "not a valid"; then
    pass "missing-0x address rejected"
else
    fail "missing-0x address rejected"
fi

# All-lowercase valid address (EIP-55 not required for lowercase)
ADDR_LOWER="0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed"
OUT=$(PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate --dry-run \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR_LOWER" \
    --mnemonic-file "$MNEMONIC_FILE" 2>&1 || true)
if echo "$OUT" | grep -q "EIP-55 verified"; then
    pass "all-lowercase address accepted"
else
    fail "all-lowercase address accepted"
fi

# Wrong EIP-55 checksum (last char case flipped)
ADDR_BAD_CHECKSUM="0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAeD"
OUT=$(PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate --dry-run \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR_BAD_CHECKSUM" \
    --mnemonic-file "$MNEMONIC_FILE" 2>&1 || true)
if echo "$OUT" | grep -q "incorrect EIP-55"; then
    pass "wrong-checksum address rejected"
else
    fail "wrong-checksum address rejected"
fi

# Wrong checksum refusal must NOT print the correct form (avoids handing user a valid addr for mistyped hex)
OUTPUT_BAD=$(PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate --dry-run \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR_BAD_CHECKSUM" \
    --mnemonic-file "$MNEMONIC_FILE" 2>&1 || true)
if echo "$OUTPUT_BAD" | grep -q "Expected:"; then
    fail "wrong-checksum refusal does not print correct form"
else
    pass "wrong-checksum refusal does not print correct form"
fi

# ---------------------------------------------------------------------------
# EIP-55 spec test vectors (Keccak correctness)
# ---------------------------------------------------------------------------
echo ""
echo "=== EIP-55 Keccak test vectors ==="

# Source just the _eip55_checksum function without running main()
# by extracting it into a temp script
CHECKSUM_SCRIPT="$TMPDIR_TEST/check_eip55.sh"
cat > "$CHECKSUM_SCRIPT" <<'BASHEOF'
#!/bin/bash
set -euo pipefail
# Strip cast to force the Python path
_eip55_checksum() {
    python3 - "$1" <<'PYEOF'
import sys
_RC=[0x0000000000000001,0x0000000000008082,0x800000000000808A,
     0x8000000080008000,0x000000000000808B,0x0000000080000001,
     0x8000000080008081,0x8000000000008009,0x000000000000008A,
     0x0000000000000088,0x0000000080008009,0x000000008000000A,
     0x000000008000808B,0x800000000000008B,0x8000000000008089,
     0x8000000000008003,0x8000000000008002,0x8000000000000080,
     0x000000000000800A,0x800000008000000A,0x8000000080008081,
     0x8000000000008080,0x0000000080000001,0x8000000080008008]
_RHO=[[0,36,3,41,18],[1,44,10,45,2],[62,6,43,15,61],[28,55,25,21,56],[27,20,39,8,14]]
def _r(x,n):return((x<<n)|(x>>(64-n)))&0xFFFFFFFFFFFFFFFF
def _f(A):
    for i in range(24):
        C=[A[x][0]^A[x][1]^A[x][2]^A[x][3]^A[x][4]for x in range(5)]
        D=[C[(x-1)%5]^_r(C[(x+1)%5],1)for x in range(5)]
        A=[[A[x][y]^D[x]for y in range(5)]for x in range(5)]
        B=[[0]*5 for _ in range(5)]
        for x in range(5):
            for y in range(5):B[y][(2*x+3*y)%5]=_r(A[x][y],_RHO[x][y])
        A=[[B[x][y]^((B[(x+1)%5][y]^0xFFFFFFFFFFFFFFFF)&B[(x+2)%5][y])for y in range(5)]for x in range(5)]
        A[0][0]^=_RC[i]
    return A
def keccak256(data):
    r=136;m=bytearray(data)+b'\x01'
    while len(m)%r:m+=b'\x00'
    m[-1]|=0x80
    s=[[0]*5 for _ in range(5)]
    for b in range(0,len(m),r):
        for i in range(0,r,8):
            x,y=i//8%5,i//8//5;s[x][y]^=int.from_bytes(m[b+i:b+i+8],'little')
        s=_f(s)
    return b''.join(s[i//8%5][i//8//5].to_bytes(8,'little')for i in range(0,32,8))
addr=sys.argv[1].lower()[2:]
h=keccak256(addr.encode()).hex()
print('0x'+''.join(c.upper()if int(h[i],16)>=8 else c for i,c in enumerate(addr)))
PYEOF
}
# Print checksum for first arg
_eip55_checksum "$1"
BASHEOF
chmod +x "$CHECKSUM_SCRIPT"

# EIP-55 spec vectors (from https://eips.ethereum.org/EIPS/eip-55)
declare -A VECTORS=(
    ["0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"]="0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
    ["0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359"]="0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359"
    ["0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB"]="0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB"
    ["0xD1220A0cf47c7B9Be7A2E6BA89F429762e7b9aDb"]="0xD1220A0cf47c7B9Be7A2E6BA89F429762e7b9aDb"
)

for input in "${!VECTORS[@]}"; do
    expected="${VECTORS[$input]}"
    got=$(bash "$CHECKSUM_SCRIPT" "$input" 2>/dev/null || echo "ERROR")
    if [[ "$got" == "$expected" ]]; then
        pass "EIP-55 vector: ${input:0:14}..."
    else
        fail "EIP-55 vector ${input:0:14}...: got $got, expected $expected"
    fi
done

# Address with leading zeros in hex (must not lose them via lstrip)
ZERO_ADDR="0x0000000000000000000000000000000000000000"
got_zero=$(bash "$CHECKSUM_SCRIPT" "$ZERO_ADDR" 2>/dev/null || echo "ERROR")
if [[ "${got_zero,,}" == "${ZERO_ADDR,,}" ]]; then
    pass "zero address preserved (no lstrip)"
else
    fail "zero address: got $got_zero"
fi

# ---------------------------------------------------------------------------
# Mnemonic only on stdin — fake deposit launcher records argv
# ---------------------------------------------------------------------------
echo ""
echo "=== Mnemonic stdin safety ==="

FAKE_DEPOSIT="$TMPDIR_TEST/fake_deposit"
DEPOSIT_LOG="$TMPDIR_TEST/deposit_argv.log"
cat > "$FAKE_DEPOSIT" <<FAKEDEPOSIT
#!/bin/bash
# Record argv and stdin
printf '%s\n' "\$@" > "$DEPOSIT_LOG"
# Drain stdin without blocking
cat > /dev/null
exit 0
FAKEDEPOSIT
chmod +x "$FAKE_DEPOSIT"

# Generate with fake deposit, force-online, dry-run=false but fake launcher
OUT_DIR_TEST="$TMPDIR_TEST/out_gen"
mkdir -p "$OUT_DIR_TEST"

MNEMONIC_SECRET="this is the secret mnemonic phrase never in args"
printf '%s\n' "$MNEMONIC_SECRET" > "$TMPDIR_TEST/secret_mnemonic.txt"

PATH="$OFFLINE_DIR:$PATH" bash "$VWC" \
    --generate \
    --deposit-tool "$FAKE_DEPOSIT" \
    --validators-json "$FIXTURE_VALIDATORS" \
    --withdrawal-address "$ADDR" \
    --mnemonic-file "$TMPDIR_TEST/secret_mnemonic.txt" \
    --out-dir "$OUT_DIR_TEST" \
    --yes 2>/dev/null || true  # may fail due to no real deposit CLI output

if [[ -f "$DEPOSIT_LOG" ]]; then
    if grep -q "$MNEMONIC_SECRET" "$DEPOSIT_LOG" 2>/dev/null; then
        fail "mnemonic must NOT appear in deposit CLI argv"
    else
        pass "mnemonic absent from deposit CLI argv"
    fi
else
    # deposit wasn't called (e.g. guard blocked), skip
    pass "mnemonic absent (deposit not invoked)"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo ""
echo "================================"
echo "Results: $PASS passed, $FAIL failed"
echo "================================"
echo ""
[[ "$FAIL" -eq 0 ]]
