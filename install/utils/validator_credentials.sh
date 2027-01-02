#!/bin/bash

# Eth2 Quick Start — Validator Credentials Audit
# Read-only view of validator credential state: prefix (0x00/0x01/0x02),
# balance, status, pending queue changes, and withdrawal-address type.
#
# Works without local keystores: accepts --beacon-url + --pubkeys or --pubkey-file.
# Falls back to local keystores via validator_list.sh when neither is supplied.
#
# Usage:
#   ./install/utils/validator_credentials.sh audit
#   ./scripts/eth2qs.sh credentials audit --beacon-url http://127.0.0.1:5052 --pubkeys 0xabc...,0xdef...
#   ./scripts/eth2qs.sh credentials audit --pubkey-file /path/to/pubkeys.txt --el-rpc http://127.0.0.1:8545

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../" && pwd)"

# shellcheck source=../../lib/common_functions.sh
source "$ROOT_DIR/lib/common_functions.sh"
# shellcheck source=./validator_common.sh
source "$SCRIPT_DIR/validator_common.sh"

# Always route diagnostic output to stderr so stdout stays clean for --json consumers.
# shellcheck disable=SC2034
log_info()  { echo -e "${GREEN}[INFO]${NC} $1"   >&2; }
# shellcheck disable=SC2034
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"  >&2; }
# shellcheck disable=SC2034
log_error() { echo -e "${RED}[ERROR]${NC} $1"    >&2; }
# shellcheck source=../../exports.sh
if [[ -f "$ROOT_DIR/exports.sh" ]]; then
    source "$ROOT_DIR/exports.sh" 2>/dev/null || true
fi
if [[ -f "$ROOT_DIR/config/user_config.env" ]]; then
    # shellcheck source=/dev/null
    source "$ROOT_DIR/config/user_config.env" 2>/dev/null || true
fi

SUBCOMMAND=""
BEACON_URL=""
EL_RPC=""
PUBKEYS_ARG=""
PUBKEY_FILE=""
JSON_OUTPUT=false
CHECK_ADDRESS=""

usage() {
    cat <<'EOF'
Usage: ./install/utils/validator_credentials.sh <subcommand> [options]

Subcommands:
  audit           Read-only: show credential prefix, balance, status, queue state
  check-address   Classify a withdrawal address: EOA / EIP-7702 / contract wallet

Options (audit):
  --beacon-url <url>   Beacon REST API base URL (auto-detected if omitted)
  --el-rpc <url>       Execution layer RPC for withdrawal-address type check (optional)
  --pubkeys <csv>      Comma-separated 0x-prefixed pubkeys or indices
  --pubkey-file <path> File with one pubkey per line (or CSV on first line)
  --json               Machine-readable output
  --help               Show this help

Options (check-address):
  --address <addr>     Execution address to classify (required)
  --el-rpc <url>       Execution layer RPC (default: http://127.0.0.1:8545)
EOF
}

# ---------------------------------------------------------------------------
# Beacon API helpers
# ---------------------------------------------------------------------------

# Returns JSON array of validator objects from /eth/v1/beacon/states/head/validators
# filtered to the given pubkeys (comma-separated).
_query_validators() {
    local beacon_url="$1"
    local ids_csv="$2"  # comma-separated pubkeys or indices

    local url="${beacon_url}/eth/v1/beacon/states/head/validators?id=${ids_csv}"
    local resp
    resp=$(curl -sf --max-time 15 "$url" 2>/dev/null || echo "")
    if [[ -z "$resp" ]]; then
        printf '[]'
        return
    fi
    printf '%s' "$resp" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    data = d.get('data', []) if isinstance(d, dict) else []
    print(json.dumps(data if isinstance(data, list) else []))
except Exception:
    print('[]')
"
}

# Returns JSON object mapping validator index→list of accepted BLS-to-execution changes in the pool.
_query_pending_bls_changes() {
    local beacon_url="$1"
    local url="${beacon_url}/eth/v1/beacon/pool/bls_to_execution_changes"
    local resp
    resp=$(curl -sf --max-time 10 "$url" 2>/dev/null || echo "")
    if [[ -z "$resp" ]]; then
        printf '{}'
        return
    fi
    printf '%s' "$resp" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    items = d.get('data', [])
    by_index = {}
    for item in items:
        msg = item.get('message', item)
        if not isinstance(msg, dict):
            continue
        idx = msg.get('validator_index')
        if idx is None or isinstance(idx, bool):
            continue
        by_index.setdefault(str(idx).strip(), []).append(item)
    print(json.dumps(by_index))
except Exception:
    print('{}')
"
}

# Returns address type string: EOA, EIP-7702, contract, unknown, or skip.
_query_address_type() {
    local el_rpc="$1"
    local addr="$2"

    if [[ -z "$el_rpc" || -z "$addr" || "$addr" == "0x0000000000000000000000000000000000000000" ]]; then
        printf 'skip'
        return
    fi

    local payload resp
    payload=$(python3 -c 'import json, sys; print(json.dumps({"jsonrpc":"2.0","method":"eth_getCode","params":[sys.argv[1],"latest"],"id":1}))' "$addr" 2>/dev/null || true)
    if [[ -z "$payload" ]]; then
        printf 'skip'
        return
    fi
    resp=$(curl -sf --max-time 8 \
        -X POST "$el_rpc" \
        -H "Content-Type: application/json" \
        -d "$payload" \
        2>/dev/null || echo "")

    if [[ -z "$resp" ]]; then
        printf 'skip'
        return
    fi

    printf '%s' "$resp" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    if 'error' in d:
        print('skip')
        sys.exit()
    code = d.get('result', '0x')
    if len(code) <= 4:
        print('EOA')
    elif code.lower().startswith('0xef0100'):
        print('EIP-7702')
    else:
        print('contract')
except Exception:
    print('skip')
"
}

# Batched variant of _query_address_type: one JSON-RPC batch request and one
# python pass for all unique addresses. Falls back to per-address lookups when
# the endpoint rejects batches or returns a non-array response.
_query_address_types() {
    local el_rpc="$1"
    shift
    local addresses=("$@")
    local addr_json payload resp result=""
    local filtered=()
    local addr

    for addr in "${addresses[@]}"; do
        if [[ -n "$addr" ]]; then
            filtered+=("$addr")
        fi
    done
    if [[ ${#filtered[@]} -eq 0 ]]; then
        printf '{}'
        return
    fi

    addr_json=$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1:]))' "${filtered[@]}" 2>/dev/null || echo "[]")
    payload=$(python3 -c '
import json, sys
addresses = json.loads(sys.argv[1])
print(json.dumps([
    {"jsonrpc": "2.0", "method": "eth_getCode", "params": [addr, "latest"], "id": i}
    for i, addr in enumerate(addresses)
]))
' "$addr_json" 2>/dev/null || true)
    if [[ -n "$payload" ]]; then
        resp=$(curl -sf --max-time 8 \
            -X POST "$el_rpc" \
            -H "Content-Type: application/json" \
            -d "$payload" \
            2>/dev/null || echo "")
    else
        resp=""
    fi

    if [[ -n "$resp" ]]; then
        result=$(printf '%s' "$resp" | python3 -c '
import json, sys
addresses = json.loads(sys.argv[1])
try:
    response = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if not isinstance(response, list):
    sys.exit(1)
by_id = {}
for item in response:
    if isinstance(item, dict) and "id" in item:
        by_id[item["id"]] = item
out = {}
for i, addr in enumerate(addresses):
    if addr == "0x0000000000000000000000000000000000000000":
        out[addr] = "skip"
        continue
    item = by_id.get(i)
    if not isinstance(item, dict):
        # A batch-level rejection (e.g. error with id null) or truncated
        # response leaves ids missing; fall back to per-address lookups.
        sys.exit(1)
    if "error" in item:
        out[addr] = "skip"
        continue
    code = item.get("result", "0x")
    if not isinstance(code, str):
        out[addr] = "skip"
    elif len(code) <= 4:
        out[addr] = "EOA"
    elif code.lower().startswith("0xef0100"):
        out[addr] = "EIP-7702"
    else:
        out[addr] = "contract"
print(json.dumps(out))
' "$addr_json" 2>/dev/null) || result=""
    fi

    if [[ -n "$result" ]]; then
        printf '%s' "$result"
        return
    fi

    local type types=()
    for addr in "${filtered[@]}"; do
        types+=("$(_query_address_type "$el_rpc" "$addr")")
    done
    printf '%s\n' "${types[@]}" | python3 -c '
import json, sys
addresses = json.loads(sys.argv[1])
types = [line.rstrip("\n") for line in sys.stdin]
print(json.dumps({addr: kind for addr, kind in zip(addresses, types)}))
' "$addr_json"
}

print_empty_audit() {
    python3 - "$1" <<'PY'
import json
import sys
from datetime import datetime, timezone

print(json.dumps({
    "validators": [],
    "beacon_url": sys.argv[1],
    "generated_at_utc": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
}))
PY
}

# ---------------------------------------------------------------------------
# Main audit command
# ---------------------------------------------------------------------------

cmd_audit() {
    local beacon_url="$BEACON_URL"
    if [[ -z "$beacon_url" ]]; then
        beacon_url=$(detect_beacon_url)
    fi

    # Build pubkeys list from args, file, or local keystores
    local pubkeys_csv=""
    if [[ -n "$PUBKEYS_ARG" ]]; then
        pubkeys_csv="$PUBKEYS_ARG"
    elif [[ -n "$PUBKEY_FILE" ]]; then
        if [[ ! -f "$PUBKEY_FILE" ]]; then
            log_error "Pubkey file not found: $PUBKEY_FILE"
            return 1
        fi
        # Accept one-per-line or CSV on first line
        pubkeys_csv=$(tr '\n' ',' < "$PUBKEY_FILE" | tr -s ',' | sed 's/,$//') || true
    fi

    # If no explicit pubkeys, fall back to local keystore discovery
    local using_local=false
    if [[ -z "$pubkeys_csv" ]]; then
        if [[ ! -x "$SCRIPT_DIR/validator_list.sh" ]]; then
            log_error "No pubkeys specified and validator_list.sh not found."
            log_error "Use --pubkeys or --pubkey-file to specify validators explicitly."
            return 1
        fi
        using_local=true
        local list_json
        list_json=$("$SCRIPT_DIR/validator_list.sh" --json 2>/dev/null || echo "")
        if [[ -z "$list_json" ]]; then
            log_warn "No local validators found and no --pubkeys supplied."
            if [[ "$JSON_OUTPUT" == true ]]; then
                print_empty_audit "$beacon_url"
            fi
            return 0
        fi
        pubkeys_csv=$(python3 -c "
import json, sys
d = json.loads(sys.argv[1])
keys = [v.get('validator', {}).get('pubkey', '') for v in d.get('validators', [])]
print(','.join(k for k in keys if k))
" "$list_json" 2>/dev/null || true)
    fi

    if [[ -z "$pubkeys_csv" ]]; then
        log_warn "No validators to audit."
        if [[ "$JSON_OUTPUT" == true ]]; then
            print_empty_audit "$beacon_url"
        fi
        return 0
    fi

    log_info "Beacon: $beacon_url"
    if [[ "$using_local" == true ]]; then
        log_info "Source: local keystores"
    else
        log_info "Source: supplied pubkeys/indices"
    fi

    # Fetch validator state
    local validators_json
    validators_json=$(_query_validators "$beacon_url" "$pubkeys_csv")

    local count
    count=$(python3 -c "import json,sys; print(len(json.loads(sys.argv[1])))" "$validators_json" 2>/dev/null || echo 0)
    if [[ "$count" -eq 0 ]]; then
        log_warn "No validator data returned from beacon node."
        log_warn "The node may still be syncing or the pubkeys may not be on-chain."
        if [[ "$JSON_OUTPUT" == true ]]; then
            print_empty_audit "$beacon_url"
        fi
        return 0
    fi

    # Fetch pending BLS-to-execution changes from pool
    local pending_json
    pending_json=$(_query_pending_bls_changes "$beacon_url")

    # Build address→type cache: collect unique addresses first, then query EL
    local addr_type_json="{}"
    if [[ -n "$EL_RPC" ]]; then
        local unique_addrs=() addr
        mapfile -t unique_addrs < <(python3 -c "
import json, re, sys
vals = json.loads(sys.argv[1])
addrs = set()
if isinstance(vals, list):
    for v in vals:
        if not isinstance(v, dict):
            continue
        validator = v.get('validator')
        if not isinstance(validator, dict):
            continue
        cred = validator.get('withdrawal_credentials', '') or ''
        if not isinstance(cred, str):
            continue
        if re.fullmatch(r'0x(0[12])[0-9a-fA-F]{62}', cred):
            addr = '0x' + cred[-40:]
            addrs.add(addr.lower())
for addr in sorted(addrs):
    print(addr)
" "$validators_json" 2>/dev/null || true)

        if [[ ${#unique_addrs[@]} -gt 0 ]]; then
            addr_type_json=$(_query_address_types "$EL_RPC" "${unique_addrs[@]}")
        fi
    fi

    if [[ "$JSON_OUTPUT" == true ]]; then
        python3 - "$validators_json" "$pending_json" "$addr_type_json" "$beacon_url" <<'PYEOF'
import json, re, sys
from datetime import datetime, timezone

validators_json, pending_json, addr_type_json, beacon_url = sys.argv[1:5]
validators = json.loads(validators_json)
pending = json.loads(pending_json)
addr_types = json.loads(addr_type_json)
if not isinstance(validators, list):
    validators = []
if not isinstance(pending, dict):
    pending = {}
if not isinstance(addr_types, dict):
    addr_types = {}

def safe_balance_gwei(v):
    raw = v.get('balance', 0)
    if isinstance(raw, bool):
        return 0
    try:
        return int(raw)
    except (TypeError, ValueError, OverflowError):
        return 0

rows = []
for v in validators:
    if not isinstance(v, dict):
        continue
    validator = v.get('validator')
    if not isinstance(validator, dict):
        validator = {}
    cred = validator.get('withdrawal_credentials', '') or ''
    if not isinstance(cred, str):
        cred = ''
    prefix = cred[2:4].lower() if cred.startswith('0x') and len(cred) >= 4 else '??'
    pubkey = validator.get('pubkey', '?')
    if not isinstance(pubkey, str):
        pubkey = '?'
    valid_cred = re.fullmatch(r'0x(0[12])[0-9a-fA-F]{62}', cred) is not None
    addr = ('0x' + cred[-40:]) if valid_cred else ''
    addr_type = addr_types.get(addr.lower(), '') if addr else ''
    has_pending = str(v.get('index', '')).strip() in pending
    rows.append({
        'index': v.get('index', '?'),
        'pubkey': pubkey,
        'status': v.get('status', '?'),
        'balance_gwei': safe_balance_gwei(v),
        'withdrawal_credentials': cred,
        'credential_prefix': '0x' + prefix,
        'withdrawal_address': addr,
        'withdrawal_address_type': addr_type,
        'pending_bls_change': has_pending,
    })

out = {
    'beacon_url': beacon_url,
    'generated_at_utc': datetime.now(timezone.utc).isoformat().replace('+00:00', 'Z'),
    'validators': rows,
}
print(json.dumps(out, indent=2))
PYEOF
    else
        python3 - "$validators_json" "$pending_json" "$addr_type_json" <<'PYEOF'
import json, re, sys

validators = json.loads(sys.argv[1])
pending = json.loads(sys.argv[2])
addr_types = json.loads(sys.argv[3])
if not isinstance(validators, list):
    validators = []
if not isinstance(pending, dict):
    pending = {}
if not isinstance(addr_types, dict):
    addr_types = {}

def safe_balance_gwei(v):
    raw = v.get('balance', 0)
    if isinstance(raw, bool):
        return 0
    try:
        return int(raw)
    except (TypeError, ValueError, OverflowError):
        return 0

validators = [v for v in validators if isinstance(v, dict)]

COLS = {
    'index':  8,
    'pubkey': 20,
    'prefix': 7,
    'status': 22,
    'balance': 14,
    'withdrawal_addr': 44,
    'queue': 9,
}

hdr = (f"{'Index':<{COLS['index']}}  {'Pubkey (truncated)':<{COLS['pubkey']}}  "
       f"{'Prefix':<{COLS['prefix']}}  {'Status':<{COLS['status']}}  "
       f"{'Balance (ETH)':<{COLS['balance']}}  {'Withdrawal Address':<{COLS['withdrawal_addr']}}  Pool")
print()
print(hdr)
print('-' * len(hdr))

for v in validators:
    validator = v.get('validator')
    if not isinstance(validator, dict):
        validator = {}
    cred = validator.get('withdrawal_credentials', '') or ''
    if not isinstance(cred, str):
        cred = ''
    prefix = '0x' + (cred[2:4].lower() if cred.startswith('0x') and len(cred) >= 4 else '??')
    pubkey = validator.get('pubkey', '?')
    if not isinstance(pubkey, str):
        pubkey = '?'
    pubkey_short = pubkey[:6] + '..' + pubkey[-12:] if len(pubkey) > 20 else pubkey
    idx = str(v.get('index', '?'))
    status = v.get('status', '?')
    try:
        balance = safe_balance_gwei(v) / 1e9
    except OverflowError:
        balance = 0.0
    valid_cred = re.fullmatch(r'0x(0[12])[0-9a-fA-F]{62}', cred) is not None
    addr = ('0x' + cred[-40:]) if valid_cred else ''
    addr_type = addr_types.get(addr.lower(), '') if addr else ''
    addr_display = addr if not addr_type else f'{addr} ({addr_type})'
    has_pending = str(v.get('index', '')).strip() in pending
    queue = 'accepted' if has_pending else ''

    print(f"{idx:<{COLS['index']}}  {pubkey_short:<{COLS['pubkey']}}  "
          f"{prefix:<{COLS['prefix']}}  {status:<{COLS['status']}}  "
          f"{balance:<{COLS['balance']}.6f}  {addr_display:<{COLS['withdrawal_addr']}}  {queue}")

print('-' * len(hdr))
print(f'  {len(validators)} validator(s)')
print()
PYEOF
    fi
}

# ---------------------------------------------------------------------------
# check-address: classify a withdrawal address and explain pubkey exposure
# ---------------------------------------------------------------------------

cmd_check_address() {
    local addr="$CHECK_ADDRESS"
    local el_rpc="${EL_RPC:-http://127.0.0.1:8545}"

    if [[ -z "$addr" ]]; then
        log_error "--address is required for check-address"
        usage >&2
        exit 1
    fi

    # Normalize to EIP-55 checksum form (Keccak-256, no external deps)
    local checksum
    checksum=$(python3 -c '
import sys,re
addr=sys.argv[1].strip()
if not addr.startswith("0x") or len(addr)!=42 or not re.match(r"^[0-9a-fA-F]{40}$",addr[2:]):
    print("invalid");sys.exit(1)
RC=[0x0000000000000001,0x0000000000008082,0x800000000000808A,0x8000000080008000,0x000000000000808B,0x0000000080000001,0x8000000080008081,0x8000000000008009,0x000000000000008A,0x0000000000000088,0x0000000080008009,0x000000008000000A,0x000000008000808B,0x800000000000008B,0x8000000000008089,0x8000000000008003,0x8000000000008002,0x8000000000000080,0x000000000000800A,0x800000008000000A,0x8000000080008081,0x8000000000008080,0x0000000080000001,0x8000000080008008]
ROT=[[0,36,3,41,18],[1,44,10,45,2],[62,6,43,15,61],[28,55,25,21,56],[27,20,39,8,14]]
rol=lambda x,n:((x<<n)|(x>>(64-n)))&0xFFFFFFFFFFFFFFFF
def f(s):
 for rc in RC:
  C=[s[x][0]^s[x][1]^s[x][2]^s[x][3]^s[x][4] for x in range(5)]
  D=[C[(x-1)%5]^rol(C[(x+1)%5],1) for x in range(5)]
  s=[[s[x][y]^D[x] for y in range(5)] for x in range(5)]
  B=[[0]*5 for _ in range(5)]
  for x in range(5):
   for y in range(5):B[y][(2*x+3*y)%5]=rol(s[x][y],ROT[x][y])
  s=[[(B[x][y]^((~B[(x+1)%5][y])&B[(x+2)%5][y]))&0xFFFFFFFFFFFFFFFF for y in range(5)] for x in range(5)]
  s[0][0]^=rc
 return s
def k256(d):
 r=136;m=bytearray(d);m.append(1)
 while len(m)%r:m.append(0)
 m[-1]|=128;st=[[0]*5 for _ in range(5)]
 for i in range(0,len(m),r):
  b=m[i:i+r]
  for j in range(17):st[j%5][j//5]^=int.from_bytes(b[j*8:j*8+8],"little")
  st=f(st)
 o=b""
 for y in range(5):
  for x in range(5):o+=st[x][y].to_bytes(8,"little")
 return o[:32].hex()
h=addr[2:].lower();kh=k256(h.encode())
print("0x"+"".join(c.upper() if int(kh[i],16)>=8 else c for i,c in enumerate(h)))
' "$addr" 2>/dev/null) || { log_error "Invalid address format: $addr"; exit 1; }

    log_info "Address: $checksum"
    local addr_type
    addr_type=$(_query_address_type "$el_rpc" "$checksum")

    case "$addr_type" in
        EOA)
            log_info "Type: EOA (externally owned account)"
            printf '\n'
            printf '  %bSecurity note:%b\n' "${YELLOW}" "${NC}"
            printf '  The first transaction you send FROM this address (e.g. a 0x01->0x02\n'
            printf '  self-consolidation, a merge, or a PQ registration) permanently exposes\n'
            printf '  its secp256k1 public key on-chain. Any future quantum-capable attacker\n'
            printf '  who breaks secp256k1 can then control the withdrawal address and:\n'
            printf '    - exit or drain the validator\n'
            printf '    - consolidate it into an attacker-controlled validator\n'
            printf '    - overwrite a PQ registration\n'
            printf '\n'
            printf '  For large stakes or long time horizons, prefer a contract wallet\n'
            printf '  (Safe, Gnosis, ERC-4337 account) whose signers can be rotated.\n'
            printf '  For stakes under ~10 ETH or a short migration window, an EOA is\n'
            printf '  acceptable if you understand the trade-off.\n'
            ;;
        EIP-7702)
            log_info "Type: EIP-7702 delegated EOA"
            printf '\n'
            printf '  %bNote:%b EIP-7702 gives this EOA contract-like behaviour, but the\n' "${YELLOW}" "${NC}"
            printf '  underlying secp256k1 key is still exposed on first transaction.\n'
            printf '  Rotation of the delegate does NOT hide the original key.\n'
            ;;
        contract)
            log_info "Type: contract wallet"
            printf '\n'
            printf '  %bGood:%b Contract wallets allow signer rotation.\n' "${GREEN}" "${NC}"
            printf '  The secp256k1 keys of individual signers are exposed only when THEY\n'
            printf '  transact. Replace signers after each sensitive operation to minimise\n'
            printf '  the window of exposure (e.g. Safe guardian rotation after each\n'
            printf '  consolidation or PQ-registration round).\n'
            ;;
        skip|unknown|*)
            log_warn "Could not classify address (EL RPC unreachable or no response)."
            printf '  Provide --el-rpc <url> pointing to a synced execution node.\n'
            exit 1
            ;;
    esac
    printf '\n'
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

main() {
    # Parse subcommand
    if [[ $# -gt 0 ]]; then
        SUBCOMMAND="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --beacon-url)
                shift; [[ $# -gt 0 ]] || { echo "Missing value for --beacon-url" >&2; exit 1; }
                BEACON_URL="$1"
                ;;
            --el-rpc)
                shift; [[ $# -gt 0 ]] || { echo "Missing value for --el-rpc" >&2; exit 1; }
                EL_RPC="$1"
                ;;
            --pubkeys)
                shift; [[ $# -gt 0 ]] || { echo "Missing value for --pubkeys" >&2; exit 1; }
                PUBKEYS_ARG="$1"
                ;;
            --pubkey-file)
                shift; [[ $# -gt 0 ]] || { echo "Missing value for --pubkey-file" >&2; exit 1; }
                PUBKEY_FILE="$1"
                ;;
            --json)
                JSON_OUTPUT=true
                ;;
            --address)
                shift; [[ $# -gt 0 ]] || { echo "Missing value for --address" >&2; exit 1; }
                CHECK_ADDRESS="$1"
                ;;
            -h|--help)
                usage; exit 0
                ;;
            *)
                echo "Unknown option: $1" >&2; usage >&2; exit 1
                ;;
        esac
        shift
    done

    case "$SUBCOMMAND" in
        audit)
            cmd_audit
            ;;
        check-address)
            cmd_check_address
            ;;
        ""|help|-h|--help)
            usage
            ;;
        *)
            echo "Unknown subcommand: $SUBCOMMAND" >&2
            usage >&2
            exit 1
            ;;
    esac
}

main "$@"
