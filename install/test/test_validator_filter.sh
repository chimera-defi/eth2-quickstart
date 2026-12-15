#!/bin/bash
# Unit tests for install/utils/validator_filter.py (balance / withdrawal-type / status).
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
FILTER="$PROJECT_ROOT/install/utils/validator_filter.py"

PASS=0
FAIL=0

FIXTURE="$(mktemp /tmp/vfilter_XXXXXX.json)"
trap 'rm -f "$FIXTURE"' EXIT
cat > "$FIXTURE" <<'JSON'
{"data":[
  {"index":"1","balance":"32000000000","status":"active_ongoing","validator":{"pubkey":"0xaa","withdrawal_credentials":"0x010000000000000000000000aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}},
  {"index":"2","balance":"16000000000","status":"active_ongoing","validator":{"pubkey":"0xbb","withdrawal_credentials":"0x00bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}},
  {"index":"3","balance":"2048000000000","status":"active_ongoing","validator":{"pubkey":"0xcc","withdrawal_credentials":"0x020000000000000000000000cccccccccccccccccccccccccccccccccccccccc"}},
  {"index":"4","balance":"31000000000","status":"exited_unslashed","validator":{"pubkey":"0xdd","withdrawal_credentials":"0x010000000000000000000000dddddddddddddddddddddddddddddddddddddddd"}}
]}
JSON

# count(expected, label, filter-args...)
count() {
    local expected="$1" label="$2"; shift 2
    local got
    got=$(python3 "$FILTER" "$FIXTURE" "$@" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"]))')
    if [[ "$got" == "$expected" ]]; then
        echo "PASS: $label (got $got)"; PASS=$((PASS+1))
    else
        echo "FAIL: $label (expected $expected, got $got)"; FAIL=$((FAIL+1))
    fi
}

count 4 "no filter"
count 2 "withdrawal-type 0x01" --withdrawal-type 0x01
count 1 "withdrawal-type 0x00" --withdrawal-type 0x00
count 1 "withdrawal-type 0x02" --withdrawal-type 0x02
count 2 "min-balance 32"       --min-balance 32
count 2 "max-balance 31"       --max-balance 31
count 2 "min 17 max 100"       --min-balance 17 --max-balance 100
count 1 "status exited"        --status exited
count 1 "0x01 AND min 32"      --withdrawal-type 0x01 --min-balance 32
count 0 "0x02 AND max 100"     --withdrawal-type 0x02 --max-balance 100

# expect_error(expected_rc, label, input-file, filter-args...)
expect_error() {
    local expected_rc="$1" label="$2" input="$3"; shift 3
    local rc=0 err=""
    err=$(python3 "$FILTER" "$input" "$@" 2>&1 >/dev/null) || rc=$?
    if [[ "$rc" == "$expected_rc" ]] && [[ "$err" != *"Traceback"* ]] && [[ -n "$err" ]]; then
        echo "PASS: $label (rc=$rc)"; PASS=$((PASS+1))
    else
        echo "FAIL: $label (expected rc=$expected_rc, got rc=$rc, err=$err)"; FAIL=$((FAIL+1))
    fi
}

# invalid withdrawal type rejected (exit 2)
expect_error 2 "invalid withdrawal-type rejected" "$FIXTURE" --withdrawal-type 0x99
expect_error 2 "missing file rejected" "/tmp/does-not-exist-validator-filter.json"
expect_error 2 "non-finite min-balance rejected" "$FIXTURE" --min-balance nan
expect_error 2 "non-finite max-balance rejected" "$FIXTURE" --max-balance inf

BAD_JSON="$(mktemp /tmp/vfilter_bad_XXXXXX.json)"
EMPTY_JSON="$(mktemp /tmp/vfilter_empty_XXXXXX.json)"
ARRAY_JSON="$(mktemp /tmp/vfilter_array_XXXXXX.json)"
NODATA_JSON="$(mktemp /tmp/vfilter_nodata_XXXXXX.json)"
ENTRIES_JSON="$(mktemp /tmp/vfilter_entries_XXXXXX.json)"
HOSTILE_JSON="$(mktemp /tmp/vfilter_hostile_XXXXXX.json)"
trap 'rm -f "$FIXTURE" "$BAD_JSON" "$EMPTY_JSON" "$ARRAY_JSON" "$NODATA_JSON" "$ENTRIES_JSON" "$HOSTILE_JSON"' EXIT
printf 'not json' > "$BAD_JSON"
printf '' > "$EMPTY_JSON"
printf '[]' > "$ARRAY_JSON"
printf '{"data":"oops"}' > "$NODATA_JSON"
printf '%s' '{"data":[{"balance":"abc"},null,{"balance":true,"validator":{}},{"balance":"32000000000","status":"active_ongoing","validator":null},{"balance":"1","validator":{"withdrawal_credentials":123}}]}' > "$HOSTILE_JSON"

expect_error 2 "malformed JSON rejected" "$BAD_JSON"
expect_error 2 "empty input rejected" "$EMPTY_JSON"
expect_error 2 "non-object input rejected" "$ARRAY_JSON"
expect_error 2 "non-list data rejected" "$NODATA_JSON"

got=$(python3 "$FILTER" "$HOSTILE_JSON" 2>/dev/null | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"]))') || got=error
if [[ "$got" == "2" ]]; then
    echo "PASS: malformed entries skipped without crashing (got 2)"; PASS=$((PASS+1))
else
    echo "FAIL: malformed entries skipped (expected 2, got $got)"; FAIL=$((FAIL+1))
fi

# stdin empty and malformed rejected cleanly
rc=0; err=$(printf '' | python3 "$FILTER" - 2>&1 >/dev/null) || rc=$?
if [[ "$rc" == "2" && "$err" != *"Traceback"* ]]; then
    echo "PASS: empty stdin rejected"; PASS=$((PASS+1))
else
    echo "FAIL: empty stdin rejected (rc=$rc err=$err)"; FAIL=$((FAIL+1))
fi

# huge input (25k validators) stays fast and exact
python3 - "$ENTRIES_JSON" <<'PYEOF'
import json, sys
rows = [
    {
        "balance": "32000000000",
        "status": "active_ongoing",
        "validator": {"withdrawal_credentials": "0x01" if i % 2 else "0x00"},
    }
    for i in range(25000)
]
with open(sys.argv[1], "w") as f:
    json.dump({"data": rows}, f)
PYEOF
got=$(python3 "$FILTER" "$ENTRIES_JSON" --withdrawal-type 0x01 2>/dev/null | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"]))') || got=error
if [[ "$got" == "12500" ]]; then
    echo "PASS: huge input filtered correctly (got 12500)"; PASS=$((PASS+1))
else
    echo "FAIL: huge input filtered (expected 12500, got $got)"; FAIL=$((FAIL+1))
fi

# concurrent runs on the same file produce identical valid outputs
tmpdir="$(mktemp -d /tmp/vfilter_conc_XXXXXX)"
trap 'rm -f "$FIXTURE" "$BAD_JSON" "$EMPTY_JSON" "$ARRAY_JSON" "$NODATA_JSON" "$ENTRIES_JSON" "$HOSTILE_JSON"; rm -rf "$tmpdir"' EXIT
ok=true
for i in 1 2 3 4 5 6; do
    python3 "$FILTER" "$FIXTURE" --min-balance 32 > "$tmpdir/out_$i.json" 2>"$tmpdir/err_$i" &
done
wait
for i in 1 2 3 4 5 6; do
    if ! cmp -s "$tmpdir/out_1.json" "$tmpdir/out_$i.json" || [[ ! -s "$tmpdir/out_$i.json" ]]; then
        ok=false
    fi
done
if [[ "$ok" == true ]] && python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["data"]))' "$tmpdir/out_1.json" | grep -qx 2; then
    echo "PASS: concurrent invocations produce identical output"; PASS=$((PASS+1))
else
    echo "FAIL: concurrent invocations diverged"; FAIL=$((FAIL+1))
fi

echo "=== validator_filter: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
