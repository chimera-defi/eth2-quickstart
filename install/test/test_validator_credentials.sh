#!/bin/bash
# Tests for install/utils/validator_credentials.sh (audit subcommand)
# Exercises: fixture-backed JSON output, human table output, missing-pubkeys path,
# EIP-7702 detection logic, and address extraction from credentials.
# Run: bash install/test/test_validator_credentials.sh

# shellcheck disable=SC2317
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../" && pwd)"
CREDS_SCRIPT="$ROOT_DIR/install/utils/validator_credentials.sh"

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

# ---------------------------------------------------------------------------
# Fixture helpers — replace curl with fixture data
# ---------------------------------------------------------------------------

FIXTURE_DIR="$(mktemp -d)"
# shellcheck disable=SC2064
trap "rm -rf '$FIXTURE_DIR'" EXIT

VALIDATORS_FIXTURE_FILE="$FIXTURE_DIR/validators_fixture.json"
cat > "$VALIDATORS_FIXTURE_FILE" <<'JSONEOF'
{"data":[
  {"index":"1","balance":"32000000000","status":"active_ongoing","validator":{
    "pubkey":"0xaabbcc","withdrawal_credentials":"0x00aabbcc00000000000000000000000000000000000000000000000000000000"}},
  {"index":"2","balance":"32100000000","status":"active_ongoing","validator":{
    "pubkey":"0xddeeff","withdrawal_credentials":"0x01000000000000000000000011223344556677889900aabbccddeeff11223344"}}
]}
JSONEOF

# Fake curl: returns fixtures based on URL path
FAKE_CURL="$FIXTURE_DIR/curl"
cat > "$FAKE_CURL" <<FAKECURL
#!/bin/bash
URL=""
while [[ \$# -gt 0 ]]; do
    case "\$1" in
        -sf|--max-time|-X|-H|-d) shift ;;
        *) URL="\$1" ;;
    esac
    shift
done
if echo "\${URL:-}" | grep -q "bls_to_execution"; then
    echo '{"data":[]}'
elif echo "\${URL:-}" | grep -q "validators"; then
    cat "$VALIDATORS_FIXTURE_FILE"
elif echo "\${URL:-}" | grep -q "8545"; then
    echo '{"jsonrpc":"2.0","result":"0x","id":1}'
fi
FAKECURL
chmod +x "$FAKE_CURL"
# shellcheck disable=SC2030
export PATH="$FIXTURE_DIR:$PATH"

PUBKEY_FILE="$FIXTURE_DIR/pubkeys.txt"
printf '0xaabbcc\n0xddeeff\n' > "$PUBKEY_FILE"
BEACON="http://test-beacon:5052"

# ---------------------------------------------------------------------------
# Test: script exists and is executable
# ---------------------------------------------------------------------------

echo ""
echo "=== Structure ==="
if [[ -f "$CREDS_SCRIPT" ]]; then pass "script exists"; else fail "script exists"; fi
if [[ -x "$CREDS_SCRIPT" ]]; then pass "script is executable"; else fail "script is executable"; fi
if shellcheck -x --exclude=SC2317,SC2329,SC1091,SC1090,SC2034,SC2031,SC2181 "$CREDS_SCRIPT" 2>/dev/null; then
    pass "shellcheck clean"
else
    fail "shellcheck clean"
fi

# ---------------------------------------------------------------------------
# Test: usage output
# ---------------------------------------------------------------------------

echo ""
echo "=== Usage ==="
if output=$(bash "$CREDS_SCRIPT" --help 2>&1); then
    if echo "$output" | grep -q "audit"; then pass "usage mentions audit"; else fail "usage mentions audit"; fi
else
    # --help returns 0; flag non-zero
    fail "usage --help exited non-zero"
fi

# ---------------------------------------------------------------------------
# Test: JSON output with fixture pubkeys
# ---------------------------------------------------------------------------

echo ""
echo "=== JSON output ==="
JSON_OUT=$(bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$PUBKEY_FILE" \
    --json 2>/dev/null) || JSON_OUT=""

if echo "$JSON_OUT" | python3 -c "import json,sys; d=json.load(sys.stdin); assert 'validators' in d" 2>/dev/null; then
    pass "JSON has 'validators' key"
else
    fail "JSON has 'validators' key"
fi

if echo "$JSON_OUT" | python3 -c "import json,sys; d=json.load(sys.stdin); assert 'beacon_url' in d" 2>/dev/null; then
    pass "JSON has 'beacon_url' key"
else
    fail "JSON has 'beacon_url' key"
fi

if echo "$JSON_OUT" | python3 -c "import json,sys; d=json.load(sys.stdin); assert 'generated_at_utc' in d" 2>/dev/null; then
    pass "JSON has 'generated_at_utc' key"
else
    fail "JSON has 'generated_at_utc' key"
fi

# Assert stdout is parseable JSON with no ANSI or log lines mixed in
if python3 -c "
import json, sys
raw = sys.argv[1]
# Any line starting with an ANSI escape or '[INFO]' / '[WARN]' means log leakage
lines = raw.strip().splitlines()
for line in lines:
    assert not line.startswith('\x1b['), f'ANSI escape in stdout: {line!r}'
    for tok in ('[INFO]', '[WARN]', '[ERROR]'):
        assert tok not in line, f'Log token {tok!r} leaked to stdout: {line!r}'
# Must be valid JSON
json.loads(raw)
" "$JSON_OUT" 2>/dev/null; then
    pass "JSON stdout is pure parseable JSON (no log leakage)"
else
    fail "JSON stdout is pure parseable JSON (no log leakage)"
fi

# ---------------------------------------------------------------------------
# Test: credential prefix detection
# ---------------------------------------------------------------------------

echo ""
echo "=== Credential prefix detection ==="

if echo "$JSON_OUT" | python3 -c "
import json, sys
d = json.load(sys.stdin)
vals = d.get('validators', [])
prefixes = [v.get('credential_prefix') for v in vals]
assert '0x00' in prefixes, f'No 0x00: {prefixes}'
assert '0x01' in prefixes, f'No 0x01: {prefixes}'
" 2>/dev/null; then
    pass "fixture identifies both 0x00 and 0x01 prefixes"
else
    fail "fixture identifies both 0x00 and 0x01 prefixes"
fi

if echo "$JSON_OUT" | python3 -c "
import json, sys
d = json.load(sys.stdin)
vals = d.get('validators', [])
addrs = [v.get('withdrawal_address') for v in vals if v.get('credential_prefix') == '0x01']
assert addrs and addrs[0].startswith('0x'), f'No withdrawal_address for 0x01: {addrs}'
" 2>/dev/null; then
    pass "0x01 validator has non-empty withdrawal_address"
else
    fail "0x01 validator has non-empty withdrawal_address"
fi

if echo "$JSON_OUT" | python3 -c "
import json, sys
d = json.load(sys.stdin)
vals = d.get('validators', [])
addrs = [v.get('withdrawal_address') for v in vals if v.get('credential_prefix') == '0x00']
assert all(a == '' for a in addrs), f'0x00 should have empty addr: {addrs}'
" 2>/dev/null; then
    pass "0x00 validator has empty withdrawal_address"
else
    fail "0x00 validator has empty withdrawal_address"
fi

# ---------------------------------------------------------------------------
# Test: human table output (default)
# ---------------------------------------------------------------------------

echo ""
echo "=== Human table output ==="
TABLE_OUT=$(bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$PUBKEY_FILE" 2>/dev/null) || TABLE_OUT=""

if echo "$TABLE_OUT" | grep -q "0x00"; then pass "table shows 0x00"; else fail "table shows 0x00"; fi
if echo "$TABLE_OUT" | grep -q "0x01"; then pass "table shows 0x01"; else fail "table shows 0x01"; fi
if echo "$TABLE_OUT" | grep -q "validator(s)"; then pass "table shows validator count"; else fail "table shows validator count"; fi

# ---------------------------------------------------------------------------
# Test: _query_address_type via real script code path (fake EL RPC)
# ---------------------------------------------------------------------------

echo ""
echo "=== _query_address_type via real code path ==="

# EL RPC that returns EIP-7702 code for the 0x01 validator's withdrawal address
EIP7702_CURL="$FIXTURE_DIR/curl_7702"
cat > "$EIP7702_CURL" <<FAKECURL7702
#!/bin/bash
URL=""
while [[ \$# -gt 0 ]]; do
    case "\$1" in
        -sf|--max-time|-X|-H|-d) shift ;;
        *) URL="\$1" ;;
    esac
    shift
done
if echo "\${URL:-}" | grep -q "bls_to_execution"; then
    echo '{"data":[]}'
elif echo "\${URL:-}" | grep -q "validators"; then
    cat "$VALIDATORS_FIXTURE_FILE"
else
    # EL RPC: return EIP-7702 code
    echo '{"jsonrpc":"2.0","result":"0xef01001234567890","id":1}'
fi
FAKECURL7702
chmod +x "$EIP7702_CURL"

EIP7702_DIR="$FIXTURE_DIR/eip7702_path"
mkdir -p "$EIP7702_DIR"
cp "$EIP7702_CURL" "$EIP7702_DIR/curl"
# shellcheck disable=SC2031
EIP7702_JSON=$(PATH="$EIP7702_DIR:$PATH" bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$PUBKEY_FILE" \
    --el-rpc "http://fake-el:8545" \
    --json 2>/dev/null) || EIP7702_JSON=""

if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
vals = d.get('validators', [])
addrs = [v for v in vals if v.get('credential_prefix') == '0x01']
assert addrs, 'No 0x01 validator'
assert addrs[0].get('withdrawal_address_type') == 'EIP-7702', \
    f'Expected EIP-7702, got: {addrs[0].get(\"withdrawal_address_type\")}'
" "$EIP7702_JSON" 2>/dev/null; then
    pass "_query_address_type real path: EIP-7702 code classified as EIP-7702"
else
    fail "_query_address_type real path: EIP-7702 code classified as EIP-7702"
fi

# ---------------------------------------------------------------------------
# Test: EIP-7702 detection logic (pure Python, no network)
# ---------------------------------------------------------------------------

echo ""
echo "=== EIP-7702 detection (pure logic) ==="
PYCHECK="$FIXTURE_DIR/check_eip7702.py"
cat > "$PYCHECK" <<'PYEOF'
def classify(code):
    if not code or len(code) <= 4:
        return 'EOA'
    elif code.lower().startswith('0xef0100'):
        return 'EIP-7702'
    else:
        return 'contract'

cases = [
    ('0x', 'EOA'),
    ('0xef01001234', 'EIP-7702'),
    ('0x608060405260', 'contract'),
]

fails = []
for code, expected in cases:
    got = classify(code)
    if got != expected:
        fails.append(f'{code[:12]} -> got {got}, expected {expected}')
if fails:
    print('FAIL: ' + '; '.join(fails))
PYEOF
EIP7702_FAIL=$(python3 "$PYCHECK" 2>&1 | grep "^FAIL" || true)
if [[ -z "$EIP7702_FAIL" ]]; then
    pass "EIP-7702 classifier: EOA / EIP-7702 / contract"
else
    fail "EIP-7702 classifier: $EIP7702_FAIL"
fi

# ---------------------------------------------------------------------------
# Test: withdrawal-address types are fetched in one batched EL RPC request
# ---------------------------------------------------------------------------

echo ""
echo "=== Batched address-type lookup ==="
BATCH_DIR="$FIXTURE_DIR/batch_path"
mkdir -p "$BATCH_DIR"
BATCH_VALIDATORS="$BATCH_DIR/validators.json"
BATCH_PUBKEYS="$BATCH_DIR/pubkeys.txt"
BATCH_CALLS="$BATCH_DIR/calls.log"
python3 - "$BATCH_VALIDATORS" "$BATCH_PUBKEYS" <<'PYEOF'
import json, sys
addrs = ["0x" + "0"*38 + "03", "0x" + "0"*38 + "04", "0x" + "0"*38 + "05"]
rows = []
for i, addr in enumerate(addrs):
    rows.append({"index": str(i+1), "balance": "32000000000", "status": "active_ongoing", "validator": {
        "pubkey": "0x" + f"{i+1:096x}",
        "withdrawal_credentials": "0x01" + "00"*11 + addr[2:],
    }})
open(sys.argv[1], "w").write(json.dumps({"data": rows}))
open(sys.argv[2], "w").write("\n".join(r["validator"]["pubkey"] for r in rows) + "\n")
PYEOF

cat > "$BATCH_DIR/curl" <<EOF
#!/bin/bash
URL=""
PAYLOAD=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -d) PAYLOAD="\$2"; shift 2 ;;
    --max-time|-X|-H) shift 2 ;;
    -sf) shift ;;
    *) URL="\$1"; shift ;;
  esac
done
if [[ -n "\$PAYLOAD" ]]; then
  printf '%s\n' "\$PAYLOAD" >> "$BATCH_CALLS"
  if [[ "\$PAYLOAD" == \[* ]]; then
    python3 - "\$PAYLOAD" <<'PY'
import json, sys
reqs = json.loads(sys.argv[1])
out = []
for req in reqs:
    v = int(req["params"][0], 16)
    code = "0x6000" if v % 3 == 0 else ("0xef0100123456" if v % 3 == 1 else "0x")
    out.append({"jsonrpc": "2.0", "id": req["id"], "result": code})
print(json.dumps(out))
PY
  else
    python3 - "\$PAYLOAD" <<'PY'
import json, sys
req = json.loads(sys.argv[1])
v = int(req["params"][0], 16)
code = "0x6000" if v % 3 == 0 else ("0xef0100123456" if v % 3 == 1 else "0x")
print(json.dumps({"jsonrpc": "2.0", "id": 1, "result": code}))
PY
  fi
elif [[ "\$URL" == *bls_to_execution* ]]; then
  echo '{"data":[]}'
elif [[ "\$URL" == *validators* ]]; then
  cat "$BATCH_VALIDATORS"
fi
EOF
chmod +x "$BATCH_DIR/curl"
: > "$BATCH_CALLS"

# shellcheck disable=SC2031
BATCH_JSON=$(PATH="$BATCH_DIR:$PATH" bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$BATCH_PUBKEYS" \
    --el-rpc "http://fake-el:8545" \
    --json 2>/dev/null) || BATCH_JSON=""

if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
types = {v['withdrawal_address'][-2:]: v.get('withdrawal_address_type') for v in d.get('validators', [])}
assert types == {'03': 'contract', '04': 'EIP-7702', '05': 'EOA'}, f'unexpected types: {types}'
" "$BATCH_JSON" 2>/dev/null; then
    pass "batched lookup classifies contract / EIP-7702 / EOA"
else
    fail "batched lookup classifies contract / EIP-7702 / EOA"
fi

if [[ "$(wc -l < "$BATCH_CALLS")" -eq 1 ]]; then
    pass "batched lookup sends one EL RPC request for 3 addresses"
else
    fail "batched lookup sends one EL RPC request for 3 addresses (got $(wc -l < "$BATCH_CALLS"))"
fi

# ---------------------------------------------------------------------------
# Test: batch-level rejection error array triggers per-address fallback
# ---------------------------------------------------------------------------

echo ""
echo "=== Batched lookup fallback on batch error object ==="
BATCH_ERR_DIR="$FIXTURE_DIR/batch_err_path"
mkdir -p "$BATCH_ERR_DIR"
cat > "$BATCH_ERR_DIR/curl" <<EOF
#!/bin/bash
URL=""
PAYLOAD=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -d) PAYLOAD="\$2"; shift 2 ;;
    --max-time|-X|-H) shift 2 ;;
    -sf) shift ;;
    *) URL="\$1"; shift ;;
  esac
done
if [[ -n "\$PAYLOAD" ]]; then
  if [[ "\$PAYLOAD" == \[* ]]; then
    echo '[{"jsonrpc":"2.0","error":{"code":-32600,"message":"batch disabled"},"id":null}]'
  else
    python3 - "\$PAYLOAD" <<'PYCODE'
import json, sys
req = json.loads(sys.argv[1])
v = int(req["params"][0], 16)
code = "0x6000" if v % 3 == 0 else ("0xef0100123456" if v % 3 == 1 else "0x")
print(json.dumps({"jsonrpc": "2.0", "id": 1, "result": code}))
PYCODE
  fi
elif [[ "\$URL" == *bls_to_execution* ]]; then
  echo '{"data":[]}'
elif [[ "\$URL" == *validators* ]]; then
  cat "$BATCH_VALIDATORS"
fi
EOF
chmod +x "$BATCH_ERR_DIR/curl"

# shellcheck disable=SC2031
BATCH_ERR_JSON=$(PATH="$BATCH_ERR_DIR:$PATH" bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$BATCH_PUBKEYS" \
    --el-rpc "http://fake-el:8545" \
    --json 2>/dev/null) || BATCH_ERR_JSON=""

if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
types = {v['withdrawal_address'][-2:]: v.get('withdrawal_address_type') for v in d.get('validators', [])}
assert types == {'03': 'contract', '04': 'EIP-7702', '05': 'EOA'}, f'unexpected types: {types}'
" "$BATCH_ERR_JSON" 2>/dev/null; then
    pass "batch rejection falls back to per-address classification"
else
    fail "batch rejection falls back to per-address classification"
fi

# ---------------------------------------------------------------------------
# Test: malformed withdrawal credentials do not yield bogus addresses
# ---------------------------------------------------------------------------

echo ""
echo "=== Malformed withdrawal credentials ==="
BAD_CRED_DIR="$FIXTURE_DIR/bad_cred_path"
mkdir -p "$BAD_CRED_DIR"
BAD_CRED_VALIDATORS="$BAD_CRED_DIR/validators.json"
BAD_CRED_PUBKEYS="$BAD_CRED_DIR/pubkeys.txt"
BAD_CRED_CALLS="$BAD_CRED_DIR/calls.log"
cat > "$BAD_CRED_VALIDATORS" <<'JSONEOF'
{"data":[
  {"index":"1","balance":"32000000000","status":"active_ongoing","validator":{
    "pubkey":"0xaaa","withdrawal_credentials":"0x01abcd"}},
  {"index":"2","balance":"32000000000","status":"active_ongoing","validator":{
    "pubkey":"0xbbb","withdrawal_credentials":"0x02zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"}},
  {"index":"3","balance":"32000000000","status":"active_ongoing","validator":{
    "pubkey":"0xccc","withdrawal_credentials":"0x0100"}}
]}
JSONEOF
python3 - "$BAD_CRED_VALIDATORS" "$BAD_CRED_PUBKEYS" <<'PYEOF'
import json, sys
raw = json.load(open(sys.argv[1]))
keys = [r["validator"]["pubkey"] for r in raw["data"]]
open(sys.argv[2], "w").write("\n".join(keys) + "\n")
PYEOF
cat > "$BAD_CRED_DIR/curl" <<EOF
#!/bin/bash
URL=""
PAYLOAD=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -d) PAYLOAD="\$2"; shift 2 ;;
    --max-time|-X|-H) shift 2 ;;
    -sf) shift ;;
    *) URL="\$1"; shift ;;
  esac
done
if [[ -n "\$PAYLOAD" ]]; then
  printf '%s\n' "\$PAYLOAD" >> "$BAD_CRED_CALLS"
  echo '{"jsonrpc":"2.0","id":1,"result":"0x"}'
elif [[ "\$URL" == *bls_to_execution* ]]; then
  echo '{"data":[]}'
elif [[ "\$URL" == *validators* ]]; then
  cat "$BAD_CRED_VALIDATORS"
fi
EOF
chmod +x "$BAD_CRED_DIR/curl"
: > "$BAD_CRED_CALLS"

# shellcheck disable=SC2031
BAD_CRED_JSON=$(PATH="$BAD_CRED_DIR:$PATH" bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$BAD_CRED_PUBKEYS" \
    --el-rpc "http://fake-el:8545" \
    --json 2>/dev/null) || BAD_CRED_JSON=""

if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
addrs = [v.get('withdrawal_address') for v in d.get('validators', [])]
assert addrs == ['', '', ''], f'expected no addresses for malformed credentials, got: {addrs}'
" "$BAD_CRED_JSON" 2>/dev/null; then
    pass "malformed withdrawal_credentials do not produce bogus addresses"
else
    fail "malformed withdrawal_credentials do not produce bogus addresses"
fi

if [[ ! -s "$BAD_CRED_CALLS" ]]; then
    pass "malformed withdrawal_credentials are not sent to EL RPC"
else
    fail "malformed withdrawal_credentials are not sent to EL RPC"
fi

# ---------------------------------------------------------------------------
# Test: empty pubkey file exits cleanly
# ---------------------------------------------------------------------------

echo ""
echo "=== Edge cases ==="
EMPTY_FILE="$FIXTURE_DIR/empty.txt"
touch "$EMPTY_FILE"
if bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$EMPTY_FILE" 2>/dev/null; then
    pass "empty pubkey file exits 0"
else
    fail "empty pubkey file exits 0"
fi

# Unknown option must exit non-zero
if ! bash "$CREDS_SCRIPT" audit --unknown-option 2>/dev/null; then
    pass "unknown option exits non-zero"
else
    fail "unknown option exits non-zero"
fi

# ---------------------------------------------------------------------------
# Test: pool entries match validators by validator_index, labelled accepted
# ---------------------------------------------------------------------------

echo ""
echo "=== BLS-to-execution pool matching ==="
POOL_DIR="$FIXTURE_DIR/pool_path"
mkdir -p "$POOL_DIR"
cat > "$POOL_DIR/curl" <<EOF
#!/bin/bash
URL=""
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    --max-time|-X|-H|-d) shift 2 ;;
    -sf|-s|-f) shift ;;
    *) URL="\$1"; shift ;;
  esac
done
if [[ "\$URL" == *bls_to_execution* ]]; then
  echo '{"data":[{"message":{"validator_index":"2","from_bls_pubkey":"0xdeadbeef","to_execution_address":"0x11223344556677889900aabbccddeeff11223344"},"signature":"0x01"}]}'
elif [[ "\$URL" == *validators* ]]; then
  cat "$VALIDATORS_FIXTURE_FILE"
fi
EOF
chmod +x "$POOL_DIR/curl"

# shellcheck disable=SC2031
POOL_JSON=$(PATH="$POOL_DIR:$PATH" bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$PUBKEY_FILE" \
    --json 2>/dev/null) || POOL_JSON=""

if python3 -c "
import json, sys
d = json.loads(sys.argv[1])
rows = {v['index']: v for v in d.get('validators', [])}
assert rows['2'].get('pending_bls_change') is True, rows
assert rows['1'].get('pending_bls_change') is False, rows
" "$POOL_JSON" 2>/dev/null; then
    pass "pool entry matches validator by validator_index"
else
    fail "pool entry matches validator by validator_index"
fi

# shellcheck disable=SC2031
POOL_TABLE=$(PATH="$POOL_DIR:$PATH" bash "$CREDS_SCRIPT" audit \
    --beacon-url "$BEACON" \
    --pubkey-file "$PUBKEY_FILE" 2>/dev/null) || POOL_TABLE=""

if printf '%s\n' "$POOL_TABLE" | grep -Eq '^2[[:space:]].*accepted'; then
    pass "status table labels pooled change accepted, not applied"
else
    fail "status table labels pooled change accepted, not applied"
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
