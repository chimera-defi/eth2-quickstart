#!/bin/bash
# Full devnet mock rehearsal: audit -> check-address -> 0x00->0x01 BLS change prepare/submit
# via the ethdo passthrough -> re-audit -> consolidate (self-upgrade 0x01->0x02, then merge)
# via validator_manage.sh --consolidate -> final audit.
# No mainnet access; all chain calls hit 127.0.0.1 mocks; cast and ethdo are fakes on PATH.
# Usage: test/rehearsal/run_rehearsal.sh [transcript-path]
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${1:-$ROOT/eth2qs_rehearsal.txt}"
OUT_DIR="$(dirname -- "$OUT")"
if [[ ! -d "$OUT_DIR" ]]; then
  echo "transcript output directory does not exist: $OUT_DIR" >&2
  exit 1
fi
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
cat > "$W/bin/ethdo" <<'EOF'
#!/bin/bash
# Fake ethdo: prepare/submit BLS-to-execution changes against the local mock beacon.
set -euo pipefail
if [[ "${1:-}" == "version" || "${1:-}" == "--version" ]]; then echo "1.37.0"; exit 0; fi
if [[ "${1:-}" != "validator" || "${2:-}" != "withdrawalcredentials" ]]; then
  echo "ethdo (fake) $*"
  exit 0
fi
shift 2
submit=false; dir=""; conn=""; indices=""; addr=""; mnemonic=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --submit) submit=true ;;
    --changes-dir) dir="$2"; shift ;;
    --changes-dir=*) dir="${1#*=}" ;;
    --out-dir) dir="$2"; shift ;;
    --out-dir=*) dir="${1#*=}" ;;
    --connection) conn="$2"; shift ;;
    --connection=*) conn="${1#*=}" ;;
    --validators) indices="$2"; shift ;;
    --validators=*) indices="${1#*=}" ;;
    --withdrawal-address) addr="$2"; shift ;;
    --withdrawal-address=*) addr="${1#*=}" ;;
    --mnemonic-file) mnemonic="$2"; shift ;;
    --mnemonic-file=*) mnemonic="${1#*=}" ;;
    *) echo "ethdo (fake): unknown option $1" >&2; exit 1 ;;
  esac
  shift
done
file="$dir/ethdo-bls-to-execution-change.json"
if [[ "$submit" == true ]]; then
  [[ -r "$file" ]] || { echo "ethdo (fake): missing $file" >&2; exit 1; }
  code=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    "${conn}/eth/v1/beacon/pool/bls_to_execution_changes" \
    -H 'Content-Type: application/json' --data-binary @"$file")
  n=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$file")
  echo "Submitted $n BLS-to-execution change(s) to $conn (HTTP $code)"
  [[ "$code" == "200" ]]
else
  [[ -n "$mnemonic" && -r "$mnemonic" ]] || { echo "ethdo (fake): mnemonic file not readable" >&2; exit 1; }
  mkdir -p "$dir"
  python3 - "$file" "$indices" "$addr" <<'PY'
import json, sys
path, idx_csv, addr = sys.argv[1:4]
out = [{"message": {"validator_index": int(i), "from_bls_pubkey": "0x" + "ab" * 48,
                    "to_execution_address": addr}, "signature": "0x" + "cd" * 96}
       for i in idx_csv.split(",") if i]
json.dump(out, open(path, "w"))
PY
  echo "Prepared $indices BLS-to-execution change(s) with ethdo (fake) for $addr"
fi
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
  "wallet address") echo 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;;  # address of the step 5 key
  "send "*)
    all="$*"; c="$2"; d=""; while [ $# -gt 0 ]; do [ "$1" = --data ] && d="$2"; shift; done; d="${d#0x}"
    echo "cast send $c ${all#send * }" | sed -E "s/--(password-file|keystore) [^ ]+/--\\1 <redacted-path>/g" >> "$CAST_LOG"
    curl -sf -X POST http://127.0.0.1:19000/__consolidate -d "{\"src\":\"0x${d:0:96}\",\"tgt\":\"0x${d:96:96}\"}" >/dev/null
    echo "0x$(printf '%064d' 1)";;  # --async prints only the transaction hash
  "receipt "*) echo '{"status":"0x1"}';;
  *) echo "cast $1 to=$2 ${*:3}" | sed -E 's/--(password-file|keystore) [^ ]+/--\1 <redacted-path>/g' >> "$CAST_LOG";;
esac
EOF
chmod +x "$W/bin/"*
export CAST_LOG="$W/cast.log"; : > "$CAST_LOG"
export PATH="$W/bin:$PATH"

# Throwaway test vector, not a real mnemonic. The fake ethdo only checks it is readable.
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
echo "# Generated by test/rehearsal/run_rehearsal.sh; cast and ethdo are fakes; mnemonic and key are public test vectors."
step "Step 1: credentials audit (before)"
run "$Q" credentials audit --beacon-url "$BEACON" --pubkeys "$PKS"
step "Step 2: check-address"
run "$Q" credentials check-address --address "$ADDR" --el-rpc "$EL"
step "Step 3a: ethdo passthrough change-prepare (0x00 -> 0x01)"
run "$Q" "do" validator withdrawalcredentials --validators=100,101,102 \
  --withdrawal-address "$ADDR" --mnemonic-file "$W/mnemonic.txt" --out-dir "$W/ethdo-changes"
step "Step 3b: ethdo passthrough change-submit (0x00 -> 0x01)"
run "$Q" "do" validator withdrawalcredentials --submit --changes-dir "$W/ethdo-changes" \
  --connection "$BEACON"
step "Step 4: credentials audit (after the change)"
run "$Q" credentials audit --beacon-url "$BEACON" --pubkeys "$PKS"
step "Step 5a: consolidate-prepare via validator_manage.sh --consolidate --dry-run (self-upgrade 0x01 -> 0x02)"
run "$W/repo/install/utils/validator_manage.sh" --consolidate --dry-run --el-rpc "$EL" --beacon-url "$BEACON" \
  --source-pubkey "$PK1" --target-pubkey "$PK1"
step "Step 5b: consolidate-submit via validator_manage.sh --consolidate (self-upgrade)"
run "$W/repo/install/utils/validator_manage.sh" --consolidate --el-rpc "$EL" --beacon-url "$BEACON" \
  --source-pubkey "$PK1" --target-pubkey "$PK1" --yes \
  <<< "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
step "Step 5c: consolidate-submit via validator_manage.sh --consolidate (merge validator 101 into 100)"
run "$W/repo/install/utils/validator_manage.sh" --consolidate --el-rpc "$EL" --beacon-url "$BEACON" \
  --source-pubkey "$PK2" --target-pubkey "$PK1" --yes \
  <<< "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
step "Step 6: ethdo passthrough version"
run "$Q" "do" version
step "Mock chain record"
sed -E 's/^/  /' "$W/chain.log"
echo "  cast calls:"; sed -E 's/^/    /' "$CAST_LOG"
step "Step 7: audit after consolidation"
run "$Q" credentials audit --beacon-url "$BEACON" --pubkeys "$PKS"
} > "$W/transcript.txt"
if [[ "$FAILS" -ne 0 || ! -s "$W/chain.log" ]]; then echo "rehearsal FAILED ($FAILS step(s) exited non-zero); transcript not written" >&2; exit 1; fi
if ! cp "$W/transcript.txt" "$OUT"; then
  echo "failed to write transcript to $OUT" >&2
  exit 1
fi
echo "wrote $OUT"
