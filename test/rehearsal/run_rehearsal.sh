#!/bin/bash
# Full devnet mock rehearsal: audit -> check-address -> 0x00->0x01 change (generate+submit)
# -> re-audit -> consolidate (self-upgrade 0x01->0x02, then merge) -> ethdo passthrough.
# No mainnet access; all chain calls hit 127.0.0.1 mocks; deposit/cast/ethdo are fakes on PATH.
# Usage: test/rehearsal/run_rehearsal.sh [transcript-path]
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${1:-$ROOT/eth2qs_rehearsal.txt}"
W="$(mktemp -d)"; MOCK_PID=""
cleanup() { if [[ -n "$MOCK_PID" ]]; then kill "$MOCK_PID" 2>/dev/null; wait "$MOCK_PID" 2>/dev/null; fi; rm -rf "$W"; }
trap cleanup EXIT
BEACON=http://127.0.0.1:19000; EL=http://127.0.0.1:19001
ADDR=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266  # address of the public anvil test key used in step 5
mkdir -p "$W/bin" "$W/repo"

port_in_use() {
  local port="$1"
  python3 - "$port" <<'PYPORT'
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    s.bind(("127.0.0.1", int(sys.argv[1])))
except OSError:
    sys.exit(0)
finally:
    s.close()
sys.exit(1)
PYPORT
}
for port in 19000 19001; do
  if port_in_use "$port"; then
    echo "mock chain cannot start: port $port is already in use" >&2
    exit 1
  fi
done
if [[ "${REHEARSAL_PORT_CHECK_ONLY:-0}" == "1" ]]; then exit 0; fi

: > "$W/chain.log"; python3 "$ROOT/test/rehearsal/mock_chain.py" "$W/chain.log" & MOCK_PID=$!
ok=""; for _ in $(seq 50); do
  kill -0 "$MOCK_PID" 2>/dev/null || { echo "mock chain exited before becoming ready" >&2; exit 1; }
  curl -sf --max-time 0.5 "$BEACON/eth/v1/node/health" >/dev/null &&
    curl -sf --max-time 0.5 -X POST "$EL" -H 'Content-Type: application/json' \
      -d '{"jsonrpc":"2.0","id":1,"method":"eth_chainId","params":[]}' >/dev/null && { ok=1; break; }
  sleep 0.1
done
[[ -n "$ok" ]] || { echo "mock chain did not respond on :19000/:19001" >&2; exit 1; }
kill -0 "$MOCK_PID" 2>/dev/null || { echo "mock chain exited before becoming ready" >&2; exit 1; }

# --- fakes on PATH ---------------------------------------------------------
cat > "$W/bin/deposit" <<'EOF'
#!/bin/bash
# Fake staking-deposit-cli: reads mnemonic on stdin (discarded), writes one change file.
dir="" idx="" addr=""
for a in "$@"; do case "$a" in
  --bls_to_execution_changes_folder=*) dir="${a#*=}";; --validator_indices=*) idx="${a#*=}";;
  --execution_address=*) addr="${a#*=}";; esac; done
cat >/dev/null
python3 - "$dir" "$idx" "$addr" <<'PY'
import json,sys,time
d,idx,addr=sys.argv[1:4]
out=[{"message":{"validator_index":i,"from_bls_pubkey":"0x"+"ab"*48,"to_execution_address":addr},
      "signature":"0x"+"cd"*96} for i in idx.split(",")]
json.dump(out,open(f"{d}/bls_to_execution_change-{int(time.time())}.json","w"))
PY
echo "Generated BLS-to-execution change for validator indices: $idx (fake deposit CLI)"
EOF
cat > "$W/bin/cast" <<'EOF'
#!/bin/bash
# Fake foundry cast: records the non-secret args; wallet import consumes stdin.
case "$1 $2" in
  "wallet import")
    echo "cast wallet import --interactive (key via tty prompt, temp keystore)" >> "$CAST_LOG"
    keystore_dir="" account=""
    shift 2
    while [ $# -gt 0 ]; do
      case "$1" in
        --keystore-dir) shift; keystore_dir="$1";;
        --interactive) ;;
        *) account="$1";;
      esac
      shift
    done
    printf 'Enter private key:'; IFS= read -r _key
    printf 'Enter password: '; IFS= read -r _password
    mkdir -p "$keystore_dir"; echo '{}' > "$keystore_dir/$account";;
  "to-checksum-address "*) echo "$2";;
  "send "*)
    all="$*"; c="$2"; d=""; while [ $# -gt 0 ]; do [ "$1" = --data ] && d="$2"; shift; done; d="${d#0x}"
    echo "cast send $c ${all#send * }" | sed -E "s/--(password-file|keystore) [^ ]+/--\\1 <redacted-path>/g" >> "$CAST_LOG"
    curl -sf -X POST http://127.0.0.1:19000/__consolidate -d "{\"src\":\"0x${d:0:96}\",\"tgt\":\"0x${d:96:96}\"}" >/dev/null
    echo "tx sent: status 1 (success)  [fake cast]";;
  *) echo "cast $1 to=$2 ${*:3}" | sed -E 's/--(password-file|keystore) [^ ]+/--\1 <redacted-path>/g' >> "$CAST_LOG";;
esac
EOF
cat > "$W/bin/ethdo" <<'EOF'
#!/bin/bash
echo "ethdo (fake) $*"; [[ "$1" == "version" ]] && echo "1.37.0"
EOF
chmod +x "$W/bin/"*
export CAST_LOG="$W/cast.log"; : > "$CAST_LOG"
export PATH="$W/bin:$PATH"

# Throwaway test vector, not a real mnemonic. The fake deposit CLI discards it.
printf '%s\n' "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about" > "$W/mnemonic.txt"
chmod 600 "$W/mnemonic.txt"
PK1=0xabc1$(printf '0%.0s' $(seq 91))1; PK2=0xabc2$(printf '0%.0s' $(seq 91))2
PKS="$PK1,$PK2,0xabc3$(printf '0%.0s' $(seq 91))3"

# Repo copy so the local-keystore inventory (validator_list.sh) can be stubbed
# with the mock beacon's view, since a devnet has no validator service to ask.
rsync -a --exclude .git --exclude frontend --exclude node_modules "$ROOT/" "$W/repo/"
cat > "$W/repo/install/utils/validator_list.sh" <<EOF
#!/bin/bash
curl -sf "$BEACON/eth/v1/beacon/states/head/validators?id=$PKS" | python3 -c '
import json,sys
print(json.dumps({"client":"prysm","beacon_url":"$BEACON","beacon_query_status":"ok","validators":json.load(sys.stdin)["data"]}))'
EOF
chmod +x "$W/repo/install/utils/validator_list.sh"
Q="$W/repo/scripts/eth2qs.sh"

step() { printf '\n## %s\n' "$1"; }
FAILS=0
run() { printf '$ %s\n' "$*" | sed "s#$W/repo/#./#;s#$ROOT/#./#;s#$W#<tmp>#g"; "$@" 2>&1 | sed -E "s#$W#<tmp>#g;s#/tmp/tmp\.[A-Za-z0-9]+#<tmp>#g;s#$ROOT#.#g;s/bls_to_execution_change-[0-9]+\.json/bls_to_execution_change-<timestamp>.json/g;s/\x1b\[[0-9;]*m//g"; [[ ${PIPESTATUS[0]} -eq 0 ]] || { FAILS=$((FAILS+1)); echo "FAILED: ${*:1:4}" >&2; }; }

{
echo "# eth2qs Devnet Rehearsal Transcript (full)"
echo "# Scenario: Prysm, 3 validators, all 0x00 credentials; mock beacon $BEACON, mock EL $EL"
echo "# Generated by test/rehearsal/run_rehearsal.sh; deposit, cast and ethdo are fakes; mnemonic and key are public test vectors."
step "Step 1: credentials audit (before)"
run "$Q" credentials audit --beacon-url "$BEACON" --pubkeys "$PKS"
step "Step 2: check-address"
run "$Q" credentials check-address --address "$ADDR" --el-rpc "$EL"
step "Step 3a: change-prepare (generate signed BLS-to-execution changes)"
run "$Q" credentials change-prepare --beacon-url "$BEACON" --withdrawal-address "$ADDR" \
  --mnemonic-file "$W/mnemonic.txt" --out-dir "$W/changes" --force-online
step "Step 3b: change-submit"
run "$Q" credentials change-submit --beacon-url "$BEACON" --withdrawal-address "$ADDR" \
  --out-dir "$W/changes" --yes
step "Step 4: credentials audit (after the change)"
run "$Q" credentials audit --beacon-url "$BEACON" --pubkeys "$PKS"
step "Step 5a: consolidate-prepare (self-upgrade 0x01 -> 0x02, preview)"
run "$Q" credentials consolidate-prepare --el-rpc "$EL" --source-pubkey "$PK1" --target-pubkey "$PK1"
step "Step 5b: consolidate-submit (self-upgrade)"
run "$Q" credentials consolidate-submit --el-rpc "$EL" --source-pubkey "$PK1" --target-pubkey "$PK1" --yes \
  <<< "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
step "Step 5c: consolidate-submit (merge validator 101 into 100)"
run "$Q" credentials consolidate-submit --el-rpc "$EL" --source-pubkey "$PK2" --target-pubkey "$PK1" --yes \
  <<< "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
step "Step 6: ethdo passthrough"
run "$Q" "do" version
step "Mock chain record"
sed -E 's/^/  /' "$W/chain.log"
echo "  cast calls:"; sed -E 's/^/    /' "$CAST_LOG"
step "Step 7: audit after consolidation"
run "$Q" credentials audit --beacon-url "$BEACON" --pubkeys "$PKS"
} > "$W/transcript.txt"
if [[ "$FAILS" -ne 0 || ! -s "$W/chain.log" ]]; then echo "rehearsal FAILED ($FAILS step(s) exited non-zero); transcript not written" >&2; exit 1; fi
cp "$W/transcript.txt" "$OUT"; echo "wrote $OUT"
