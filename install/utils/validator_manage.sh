#!/bin/bash

# Eth2 Quick Start — Validator Manager
# Interactive tool for local validator operations: voluntary exits and EIP-7251
# consolidations. Operates only on validators managed by this node.
#
# Usage:
#   ./install/utils/validator_manage.sh            # interactive menu
#   ./install/utils/validator_manage.sh --exit     # go straight to exit flow
#   ./install/utils/validator_manage.sh --consolidate
#
# WARNING: Voluntary exit is IRREVERSIBLE.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../" && pwd)"

# shellcheck source=../../lib/common_functions.sh
source "$ROOT_DIR/lib/common_functions.sh"
# shellcheck source=./validator_common.sh
source "$SCRIPT_DIR/validator_common.sh"
# shellcheck source=../../exports.sh
if [[ -f "$ROOT_DIR/exports.sh" ]]; then
    source "$ROOT_DIR/exports.sh" 2>/dev/null || true
fi
if [[ -f "$ROOT_DIR/config/user_config.env" ]]; then
    # shellcheck source=/dev/null
    source "$ROOT_DIR/config/user_config.env" 2>/dev/null || true
fi
# exports.sh's CHAIN ("ethereum" or "monad") picks the software to install. cast
# reads the same name as its --chain and rejects "ethereum", so keep it from cast.
export -n CHAIN

# EIP-7251 consolidation request contract (mainnet)
DEFAULT_CONSOLIDATION_CONTRACT_MAINNET="0x0000BBdDc7CE488642fb579F8B00f3a590007251"
CONSOLIDATION_CHAIN="${CONSOLIDATION_CHAIN:-${ETH_NETWORK:-mainnet}}"
if [[ -z "${CONSOLIDATION_CONTRACT:-}" && "${CONSOLIDATION_CHAIN,,}" == "mainnet" ]]; then
    CONSOLIDATION_CONTRACT="$DEFAULT_CONSOLIDATION_CONTRACT_MAINNET"
fi

ACTION=""
CONSOLIDATE_DRY_RUN=false
SRC_PUBKEY=""
TGT_PUBKEY=""
EL_RPC="${EL_RPC:-http://127.0.0.1:8545}"
AUTO_YES=false
# Who signs a consolidation: ledger, trezor, own-wallet or paste-key. Empty asks
# on a terminal and means paste-key otherwise.
SIGNER=""
MNEMONIC_INDEX=""
HD_PATH=""
WAIT_MINUTES=""
# Set by callers that source this file (validator_upgrade.sh).
VALIDATORS_DATA_FILE=""
SWITCH_NOTE=""
# What cmd_consolidate did: sent, handed-off (own wallet) or nothing.
CONSOLIDATE_OUTCOME="nothing"

# Reads one signer flag from "$@". Returns 1 if $1 is not one of them; otherwise
# sets SIGNER_FLAG_ARGS to the number of arguments used.
parse_signer_flag() {
    case "$1" in
        --ledger|--trezor|--own-wallet|--paste-key)
            if [[ -n "$SIGNER" && "$SIGNER" != "${1#--}" ]]; then
                echo "Choose only one of --ledger, --trezor, --own-wallet, --paste-key" >&2
                exit 1
            fi
            SIGNER="${1#--}"
            SIGNER_FLAG_ARGS=1
            ;;
        --mnemonic-index|--wait-minutes)
            [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || { echo "$1 takes a number" >&2; exit 1; }
            if [[ "$1" == "--mnemonic-index" ]]; then MNEMONIC_INDEX="$2"; else WAIT_MINUTES="$2"; fi
            SIGNER_FLAG_ARGS=2
            ;;
        --hd-path)
            [[ $# -ge 2 && -n "$2" ]] || { echo "Missing value for $1" >&2; exit 1; }
            HD_PATH="$2"
            SIGNER_FLAG_ARGS=2
            ;;
        *) return 1 ;;
    esac
}

check_signer_flags() {
    if [[ -n "$MNEMONIC_INDEX$HD_PATH" && "$SIGNER" != "ledger" && "$SIGNER" != "trezor" ]]; then
        echo "--mnemonic-index and --hd-path need --ledger or --trezor" >&2
        exit 1
    fi
    if [[ -n "$MNEMONIC_INDEX" && -n "$HD_PATH" ]]; then
        echo "Use --mnemonic-index or --hd-path, not both" >&2
        exit 1
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    while [[ $# -gt 0 ]]; do
        if parse_signer_flag "$@"; then
            shift "$SIGNER_FLAG_ARGS"
            continue
        fi
        case "$1" in
            --exit)          ACTION="exit" ;;
            --consolidate)   ACTION="consolidate" ;;
            --dry-run)       CONSOLIDATE_DRY_RUN=true ;;
            --source-pubkey) [[ $# -lt 2 ]] && { echo "Missing value for $1" >&2; exit 1; }; SRC_PUBKEY="$2"; shift ;;
            --target-pubkey) [[ $# -lt 2 ]] && { echo "Missing value for $1" >&2; exit 1; }; TGT_PUBKEY="$2"; shift ;;
            --el-rpc)        [[ $# -lt 2 ]] && { echo "Missing value for $1" >&2; exit 1; }; EL_RPC="$2"; shift ;;
            --beacon-url)    [[ $# -lt 2 ]] && { echo "Missing value for $1" >&2; exit 1; }; export BEACON_URL="$2"; shift ;;
            --yes)           AUTO_YES=true ;;
            --help|-h)
                cat <<'EOF'
Usage: ./install/utils/validator_manage.sh [options]

Options:
  --exit                     Initiate voluntary exit for one or more local validators
  --consolidate              Consolidate validators via EIP-7251
  --dry-run                  Preview consolidation without importing keys or sending TXs
  --source-pubkey <0xPUBKEY> Source validator pubkey (non-interactive)
  --target-pubkey <0xPUBKEY> Target validator pubkey; if same as source -> self-upgrade 0x01->0x02
  --el-rpc <URL>             Execution layer RPC (default: http://127.0.0.1:8545)
  --beacon-url <URL>         Beacon API (default: the local consensus client's port)
  --yes                      Skip the confirmation prompt (for scripted submit)
  --own-wallet               Send nothing: print what to send from your own wallet,
                             then (for a 0x02 switch) wait until the chain shows it
  --ledger | --trezor        Sign with a hardware wallet plugged into this computer
  --paste-key                Paste the withdrawal key (temporary keystore)
  --mnemonic-index <N>       Hardware wallet account number (default: try 0-9)
  --hd-path <PATH>           Hardware wallet derivation path
  --wait-minutes <N>         Wait for 0x02 after a switch (--own-wallet default: 60;
                             exit 3 if not seen in time)
  --help                     Show this help

Passing the same pubkey to --source-pubkey and --target-pubkey performs a valid
EIP-7251 self-consolidation (0x01 -> 0x02 credential upgrade).
Without options, an interactive menu is shown.

WARNING: Voluntary exit is permanent and irreversible.
EOF
                exit 0
                ;;
            *) echo "Unknown option: $1" >&2; exit 1 ;;
        esac
        shift
    done
    check_signer_flags
fi

resolve_prysm_beacon_rpc_provider() {
    local beacon_url="$1"

    if [[ -n "${PRYSM_BEACON_RPC_PROVIDER:-}" ]]; then
        printf '%s\n' "$PRYSM_BEACON_RPC_PROVIDER"
        return 0
    fi

    local host_port="${beacon_url#*://}"
    host_port="${host_port%%/*}"
    local host="${host_port%:*}"
    if [[ "$host" == "$host_port" ]]; then
        host="127.0.0.1"
    fi

    printf '%s:4000\n' "$host"
}

# =============================================================================
# LOCAL VALIDATOR LIST (delegates to validator_list.sh for correct discovery)
# =============================================================================

# Calls validator_list.sh --json, writes result to $1, prints table to stdout.
# Returns 1 if no local validators found.
load_local_validators() {
    local out_file="$1"

    if [[ -n "$VALIDATORS_DATA_FILE" ]]; then
        cp "$VALIDATORS_DATA_FILE" "$out_file" || return 2
        return 0
    fi

    if [[ ! -x "$SCRIPT_DIR/validator_list.sh" ]]; then
        log_error "validator_list.sh not found or not executable at $SCRIPT_DIR"
        return 1
    fi

    local json rc=0
    json=$("$SCRIPT_DIR/validator_list.sh" --json 2>/dev/null) || rc=$?

    if [[ "$rc" -ne 0 ]]; then
        log_error "validator_list.sh failed while loading local validators (exit ${rc})."
        return 2
    fi

    if [[ -z "$json" ]]; then
        log_warn "No local validators found. Import keys and ensure the beacon node is synced."
        return 1
    fi

    # Write to file before counting — avoids argv length limits with large validator sets.
    echo "$json" > "$out_file"

    local count
    if ! count=$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
print(len(d.get('validators', [])))
" "$out_file" 2>/dev/null); then
        log_error "validator_list.sh returned invalid JSON while loading local validators."
        return 2
    fi

    if [[ "$count" -eq 0 ]]; then
        log_warn "No local validators found. Import keys and ensure the beacon node is synced."
        return 1
    fi
    return 0
}

# Renders the validator table from the JSON file written by load_local_validators.
print_local_validators() {
    local data_file="$1"
    python3 - "$data_file" <<'PYEOF'
import json, sys

with open(sys.argv[1]) as f:
    d = json.load(f)
rows = d.get("validators", [])
if not rows:
    print("  (none)")
    sys.exit(0)
hdr = f"  {'Index':<10} {'Public Key':<98} {'Status':<22} Balance (ETH) {'WCred'}"
print()
print(hdr)
print("  " + "-" * (len(hdr) - 2))
for v in rows:
    idx = v.get("index", "?")
    pubkey = v.get("validator", {}).get("pubkey", "?")
    status = v.get("status", "?")
    bal = int(v.get("balance", 0)) / 1e9
    cred = v.get("validator", {}).get("withdrawal_credentials", "") or ""
    wcred = cred[:4].lower() if cred.startswith("0x") and len(cred) >= 4 else "?"
    print(f"  {idx:<10} {pubkey:<98} {status:<22} {bal:.6f} {wcred}")
print("  " + "-" * (len(hdr) - 2))
print(f"  {len(rows)} validator(s)\n")
PYEOF
}

validate_consolidation_selection() {
    local data_file="$1"
    local source_pubkey="$2"
    local target_pubkey="$3"

    python3 - "$data_file" "$source_pubkey" "$target_pubkey" <<'PYEOF'
import json, re, sys

data_file, source_pubkey, target_pubkey = sys.argv[1:4]
source_pubkey = source_pubkey.strip().lower()
target_pubkey = target_pubkey.strip().lower()
if not source_pubkey.startswith('0x'):
    source_pubkey = '0x' + source_pubkey
if not target_pubkey.startswith('0x'):
    target_pubkey = '0x' + target_pubkey

pubkey_re = re.compile(r'^0x[0-9a-f]{96}$')
with open(data_file) as fh:
    raw = json.load(fh)
rows = raw.get('validators', [])
inventory = {}
for row in rows:
    pubkey = str(row.get('validator', {}).get('pubkey', '')).strip().lower()
    if pubkey:
        normalized = pubkey if pubkey.startswith('0x') else '0x' + pubkey
        inventory[normalized] = row

errors = []
if not pubkey_re.match(source_pubkey):
    errors.append(f'Invalid source pubkey format: {source_pubkey}')
if not pubkey_re.match(target_pubkey):
    errors.append(f'Invalid target pubkey format: {target_pubkey}')
if source_pubkey not in inventory:
    errors.append(f'Source pubkey not found in local inventory: {source_pubkey}')
if target_pubkey not in inventory:
    errors.append(f'Target pubkey not found in local inventory: {target_pubkey}')

# EIP-7251: both validators must be active. Source needs 0x01 or 0x02
# credentials. Self-consolidation (source == target) is the 0x01 -> 0x02
# switch and needs 0x01. A merge needs a 0x02 (compounding) target. Anything
# else is silently dropped by the consensus layer and the fee is lost.
def cred_of(pk):
    return str(inventory[pk].get('validator', {}).get('withdrawal_credentials', '')).strip().lower()

if source_pubkey in inventory and target_pubkey in inventory:
    scred, tcred = cred_of(source_pubkey), cred_of(target_pubkey)
    if source_pubkey == target_pubkey:
        if not scred.startswith('0x01'):
            errors.append(f'Self-consolidation requires 0x01 withdrawal credentials (found {scred or "none"}).')
    else:
        if not (scred.startswith('0x01') or scred.startswith('0x02')):
            errors.append(f'Source validator does not have 0x01 or 0x02 withdrawal credentials (found {scred or "none"}).')
        if not tcred.startswith('0x02'):
            errors.append(f'Target validator does not have 0x02 withdrawal credentials (found {tcred or "none"}); upgrade it with a self-consolidation first.')
    for label, pk in (('Source', source_pubkey), ('Target', target_pubkey)):
        status = str(inventory[pk].get('status', '')).strip().lower()
        if status != 'active_ongoing':
            errors.append(f'{label} validator is not active (status: {status or "unknown"}); consolidation requires both validators to be active.')

if errors:
    for error in errors:
        sys.stderr.write(error + '\n')
    sys.exit(1)
PYEOF
}

resolve_selection_to_pubkeys() {
    local data_file="$1"
    local selection="$2"

    python3 - "$data_file" "$selection" <<'PYEOF'
import json, sys

data_file, selection = sys.argv[1:3]
with open(data_file) as fh:
    raw = json.load(fh)
rows = raw.get('validators', [])
by_index = {}
by_pubkey = {}
ordered = []
for row in rows:
    idx = str(row.get('index', '')).strip()
    pubkey = str(row.get('validator', {}).get('pubkey', '')).strip()
    if pubkey:
        normalized = pubkey if pubkey.startswith('0x') else f'0x{pubkey}'
        by_pubkey[normalized.lower()] = normalized
        ordered.append(normalized)
    if idx and idx not in ('None', '?') and pubkey:
        by_index[idx] = by_pubkey[normalized.lower()]

sel = selection.strip()
if sel.lower() == 'all':
    print(','.join(ordered))
    sys.exit(0)

items = [item for item in sel.replace(',', ' ').split() if item]
resolved = []
seen = set()
missing = []
for item in items:
    pubkey = by_index.get(item)
    if pubkey is None:
        pubkey = by_pubkey.get(item.lower())
    if pubkey is None:
        missing.append(item)
        continue
    key = pubkey.lower()
    if key not in seen:
        seen.add(key)
        resolved.append(pubkey)

if missing:
    sys.stderr.write('Unknown validator selection token(s): %s\n' % ', '.join(missing))
    sys.stderr.write('Use the displayed index or pubkey for a local validator.\n')
    sys.exit(1)

print(','.join(resolved))
PYEOF
}

# =============================================================================
# SHARED HELPERS
# =============================================================================

confirm_destructive() {
    local prompt="$1"
    local warning="${2:-This action CANNOT be undone.}"
    printf "\n"
    printf "  %b⚠  WARNING: %s%b\n" "${RED}" "$prompt" "${NC}"
    printf "  %b%s%b\n\n" "${RED}" "$warning" "${NC}"
    read -rp "  Type 'yes' to confirm: " answer
    [[ "$answer" == "yes" ]]
}

# =============================================================================
# VOLUNTARY EXIT
# =============================================================================

cmd_exit() {
    local client
    client=$(detect_client)
    local beacon_url
    beacon_url=$(detect_beacon_url)
    local bin
    bin=$(get_client_binary)

    printf "\n"
    log_info "=== Voluntary Validator Exit ==="
    printf "  Client : %s\n  Beacon : %s\n\n" "$client" "$beacon_url"

    local tmpfile
    tmpfile=$(mktemp /tmp/vmgr_XXXXXX.json)
    # shellcheck disable=SC2064
    trap "rm -f '$tmpfile'" EXIT

    local load_rc=0
    load_local_validators "$tmpfile" || load_rc=$?
    if [[ "$load_rc" -eq 2 ]]; then
        return 1
    elif [[ "$load_rc" -ne 0 ]]; then
        return 0
    fi
    print_local_validators "$tmpfile"

    printf "  Enter the validator index or pubkey to exit.\n"
    printf "  Separate multiple with spaces. Enter 'all' to exit all local validators.\n\n"
    read -rp "  Selection: " selection

    if [[ -z "$selection" ]]; then
        log_warn "No selection made. Aborting."
        return 0
    fi

    local resolved_pubkeys
    if ! resolved_pubkeys=$(resolve_selection_to_pubkeys "$tmpfile" "$selection"); then
        return 1
    fi
    if [[ -z "$resolved_pubkeys" ]]; then
        log_warn "No validators resolved from the selected input. Aborting."
        return 0
    fi

    if ! confirm_destructive "Voluntary exit is permanent. Validators cannot re-enter the active set."; then
        log_warn "Aborted by user."
        return 0
    fi

    printf "\n"
    _do_exit "$client" "$beacon_url" "$bin" "$resolved_pubkeys"
}

_do_exit() {
    local client="$1"
    local beacon_url="$2"
    local bin="$3"
    local pubkey_csv="$4"

    if [[ -z "$pubkey_csv" ]]; then
        log_error "No resolved validator pubkeys were provided."
        return 1
    fi

    case "$client" in
        lighthouse)
            if [[ -z "$bin" ]]; then
                log_error "Could not determine Lighthouse binary path."
                _print_manual_exit_instructions "$client" "$beacon_url"
                return 1
            fi
            local pass_file="$HOME/secrets/pass.txt"
            # Lighthouse 4+: 'lighthouse account validator exit'
            # --pubkeys accepts comma-separated list of 0x-prefixed pubkeys or indices
            log_info "Initiating exit for: $pubkey_csv"
            "$bin" account validator exit                 --beacon-node "$beacon_url"                 --no-confirmation                 --password-file "$pass_file"                 --pubkeys "$pubkey_csv"
            ;;

        prysm)
            if [[ -z "$bin" ]]; then
                log_error "Could not determine Prysm binary path."
                _print_manual_exit_instructions "$client" "$beacon_url"
                return 1
            fi
            local pass_file="$HOME/secrets/pass.txt"
            local prysm_wallet_dir="${PRYSM_WALLET_DIR:-$HOME/.eth2validators/prysm-wallet-v2}"
            local prysm_beacon_rpc_provider
            prysm_beacon_rpc_provider=$(resolve_prysm_beacon_rpc_provider "$beacon_url")
            log_info "Running Prysm voluntary exit..."
            # shellcheck disable=SC2086
            "$bin" validator accounts voluntary-exit                 --wallet-dir="$prysm_wallet_dir"                 --wallet-password-file="$pass_file"                 --beacon-rpc-provider="$prysm_beacon_rpc_provider"                 --accept-terms-of-use                 --public-keys="$pubkey_csv"
            ;;

        teku)
            if [[ -z "$bin" ]]; then
                log_error "Could not determine Teku binary path."
                _print_manual_exit_instructions "$client" "$beacon_url"
                return 1
            fi
            local validator_keys="$HOME/.local/share/teku/validator"
            log_info "Running Teku voluntary exit..."
            "$bin" voluntary-exit                 --beacon-node-api-endpoint="$beacon_url"                 --validator-public-key="$pubkey_csv"                 --validator-keys="$validator_keys/keys:$validator_keys/passwords"
            ;;

        lodestar)
            if [[ -z "$bin" ]]; then
                log_error "Could not determine Lodestar binary path."
                _print_manual_exit_instructions "$client" "$beacon_url"
                return 1
            fi
            log_info "Running Lodestar voluntary exit..."
            # shellcheck disable=SC2086
            "$bin" validator voluntary-exit                 --beaconNodes="$beacon_url"                 --dataDir="$HOME/.local/share/lodestar/validator"                 --pubkeys="$pubkey_csv"
            ;;

        nimbus)
            # Exits use nimbus_beacon_node, not the validator client.
            # Derive it from the validator service binary path (same build dir), then
            # fall back to a search under the default nimbus home.
            local nimbus_bin=""
            if [[ -n "$bin" ]]; then
                local build_dir
                build_dir=$(dirname "$bin")
                [[ -x "$build_dir/nimbus_beacon_node" ]] && nimbus_bin="$build_dir/nimbus_beacon_node"
            fi
            if [[ -z "$nimbus_bin" ]]; then
                nimbus_bin=$(find "$HOME/nimbus/build" -name "nimbus_beacon_node" -type f 2>/dev/null | head -1 || true)
            fi
            if [[ -z "$nimbus_bin" ]]; then
                log_error "Nimbus beacon node binary not found."
                _print_manual_exit_instructions "$client" "$beacon_url"
                return 1
            fi
            log_info "Running Nimbus voluntary exit..."
            local sel
            IFS=',' read -r -a pubkeys <<< "$pubkey_csv"
            for sel in "${pubkeys[@]}"; do
                [[ -n "$sel" ]] || continue
                "$nimbus_bin" deposits exit                     --data-dir="$HOME/.local/share/nimbus"                     --rest-url="$beacon_url"                     --validator="$sel"
            done
            ;;

        *)
            log_warn "Client '${client}' — showing manual exit instructions."
            _print_manual_exit_instructions "$client" "$beacon_url"
            ;;
    esac
}

_print_manual_exit_instructions() {
    local client="$1"
    local beacon_url="$2"
    printf "\n  Manual exit steps for %s:\n\n" "$client"
    printf "  Option A — ethdo (works with all clients):\n"
    printf "    ethdo validator exit --validator=<index_or_pubkey> \\\\\n"
    printf "      --connection=%s\n\n" "$beacon_url"
    printf "  Install ethdo:  pinned v1.39.1 release binary, checksum-verified (docs/VALIDATOR_MANAGEMENT.md)\n\n"
    printf "  Option B — Beacon API (requires signed VoluntaryExit message):\n"
    printf "    POST %s/eth/v1/beacon/pool/voluntary_exits\n\n" "$beacon_url"
}

# =============================================================================
# EIP-7251 CONSOLIDATION
# =============================================================================

resolve_consolidation_contract() {
    local contract="${CONSOLIDATION_CONTRACT:-}"
    if [[ -n "$contract" ]]; then
        printf '%s\n' "$contract"
        return 0
    fi

    if [[ "${CONSOLIDATION_CHAIN,,}" == "mainnet" ]]; then
        printf '%s\n' "$DEFAULT_CONSOLIDATION_CONTRACT_MAINNET"
        return 0
    fi

    log_error "No consolidation contract is configured for chain '${CONSOLIDATION_CHAIN}'. Set CONSOLIDATION_CONTRACT in config/user_config.env or exports.sh before using a non-mainnet network."
    return 1
}

query_execution_chain_id_hex() {
    local el_rpc="$1"
    curl -sf --max-time 5         -X POST "$el_rpc"         -H "Content-Type: application/json"         -d '{"jsonrpc":"2.0","method":"eth_chainId","params":[],"id":1}'         2>/dev/null | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    print(d.get('result', '0x0'))
except Exception:
    print('0x0')
"
}

# Query the current EIP-7251 consolidation fee. Unlike query_execution_chain_id_hex,
# this must fail closed: substituting zero for an unavailable/error response sends a
# transaction that the consolidation predeploy rejects for insufficient value.
query_consolidation_fee_hex() {
    local el_rpc="$1"
    local consolidation_contract="$2"
    local fee_body
    fee_body=$(cat <<EOF
{"jsonrpc":"2.0","method":"eth_call","params":[{"to":"${consolidation_contract}","data":"0x"},"latest"],"id":1}
EOF
)
    curl -sf --max-time 5         -X POST "$el_rpc"         -H "Content-Type: application/json"         -d "$fee_body"         2>/dev/null | python3 -c "
import json, re, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if not isinstance(d, dict) or 'error' in d:
    sys.exit(1)
result = d.get('result')
if not isinstance(result, str) or not re.fullmatch(r'0x[0-9a-fA-F]+', result):
    sys.exit(2)
print(result)
"
}

# The address the source validator withdraws to. Only a request sent from it
# counts: the chain ignores any other sender and the fee is gone.
consolidation_source_address() {
    python3 - "$1" "$2" <<'PYEOF'
import json, re, sys

def bare(pubkey):  # 0x optional, as in validate_consolidation_selection
    pubkey = str(pubkey).strip().lower()
    return pubkey[2:] if pubkey.startswith('0x') else pubkey

data_file, source = sys.argv[1], bare(sys.argv[2])
with open(data_file) as fh:
    rows = json.load(fh).get('validators', [])
for row in rows:
    validator = row.get('validator', {})
    if bare(validator.get('pubkey', '')) == source:
        cred = str(validator.get('withdrawal_credentials', '')).strip().lower()
        if re.fullmatch(r'0x0[12]0{22}[0-9a-f]{40}', cred):
            print('0x' + cred[-40:])
            sys.exit(0)
sys.exit(1)
PYEOF
}

# A merge is also ignored, with the transaction succeeding and the fee gone,
# when the source is too young or still owes a partial withdrawal.
consolidation_source_ready() {
    local data_file="$1" source="$2" beacon_url="$3"
    local spec head pending
    if ! spec=$(curl -sf --max-time 15 "${beacon_url}/eth/v1/config/spec") ||
        ! head=$(curl -sf --max-time 15 "${beacon_url}/eth/v1/beacon/headers/head") ||
        ! pending=$(curl -sf --max-time 30 "${beacon_url}/eth/v1/beacon/states/head/pending_partial_withdrawals"); then
        log_error "Could not ask the beacon node whether the source validator can be merged yet. Nothing was sent."
        return 1
    fi

    python3 - "$data_file" "$source" 3<<<"$spec" 4<<<"$head" 5<<<"$pending" <<'PYEOF'
import json, os, sys

def bare(pubkey):
    pubkey = str(pubkey).strip().lower()
    return pubkey[2:] if pubkey.startswith('0x') else pubkey

def stop(message):
    sys.stderr.write(message + ' Nothing was sent.\n')
    sys.exit(1)

data_file, source = sys.argv[1], bare(sys.argv[2])
try:
    spec = json.load(os.fdopen(3))['data']
    slots = int(spec['SLOTS_PER_EPOCH'])
    period = int(spec['SHARD_COMMITTEE_PERIOD'])
    epoch = int(json.load(os.fdopen(4))['data']['header']['message']['slot']) // slots
    pending = [int(w['validator_index']) for w in json.load(os.fdopen(5))['data']]
    with open(data_file) as fh:
        row = next(r for r in json.load(fh)['validators']
                   if bare(r['validator']['pubkey']) == source)
    index = int(row['index'])
    ready = int(row['validator']['activation_epoch']) + period
except (KeyError, TypeError, ValueError, StopIteration, ZeroDivisionError):
    stop('Could not read the beacon node data needed to tell whether the source validator can be merged yet.')

if epoch < ready:
    hours = (ready - epoch) * slots * int(spec.get('SECONDS_PER_SLOT', 12)) / 3600
    stop(f'The source validator is too young to merge: it can be merged from epoch {ready}, '
         f'about {hours:.1f} hours from now (epoch {epoch} now). '
         'The chain would ignore the request and keep the fee.')
if index in pending:
    stop('The source validator still has a pending partial withdrawal. '
         'The chain would ignore the request and keep the fee; send it after the withdrawal is paid.')
PYEOF
}

prepare_consolidation_signer() {
    { set +x; } 2>/dev/null
    local priv_key="$1"
    local keystore_dir="$2"
    local password_file="$3"

    if ! command -v cast &>/dev/null; then
        log_warn "'cast' not found. Install Foundry pinned v1.11.0, checksum-verified (docs/VALIDATOR_MANAGEMENT.md)"
        return 1
    fi

    local wallet_password
    wallet_password=$(python3 -c "import secrets; print(secrets.token_hex(16))")

    local account_name
    account_name="consolidation-$(date +%s)-$$"

    # cast's --interactive prompt opens /dev/tty directly; it does not read
    # piped stdin. Drive it through a pseudo-terminal instead so the private key
    # still never appears on a command line, while scripted/non-interactive
    # callers get the same import behavior. The transcript is deliberately not
    # printed: a terminal/PTY echo implementation may include sensitive input.
    if ! python3 - "$keystore_dir" "$account_name" 3<<<"$priv_key" 4<<<"$wallet_password" <<'PYEOF'
import os
import pty
import select
import signal
import sys
import time

keystore_dir, account_name = sys.argv[1:3]
private_key = os.fdopen(3).readline().rstrip("\n")
password = os.fdopen(4).readline().rstrip("\n")

pid, fd = pty.fork()
if pid == 0:
    os.execlp(
        "cast",
        "cast",
        "wallet",
        "import",
        "--interactive",
        "--keystore-dir",
        keystore_dir,
        account_name,
    )


def kill_child():
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    try:
        os.waitpid(pid, 0)
    except ChildProcessError:
        pass


buf = b""
sent_key = False
sent_password = False
status = None
deadline = time.monotonic() + 30
try:
    while time.monotonic() < deadline:
        done, wait_status = os.waitpid(pid, os.WNOHANG)
        if done == pid:
            status = wait_status
            break
        ready, _, _ = select.select([fd], [], [], 0.2)
        if not ready:
            continue
        try:
            chunk = os.read(fd, 4096)
        except OSError:
            chunk = b""
        if not chunk:
            continue
        buf += chunk
        if not sent_key and b"Enter private key" in buf:
            os.write(fd, private_key.encode() + b"\n")
            sent_key = True
        elif sent_key and not sent_password and b"Enter password" in buf:
            os.write(fd, password.encode() + b"\n")
            sent_password = True
    else:
        kill_child()
        sys.stderr.write("timed out waiting for cast wallet import\n")
        raise SystemExit(1)
finally:
    try:
        os.close(fd)
    except OSError:
        pass

if status is None or not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0:
    raise SystemExit(1)
if not (sent_key and sent_password):
    sys.stderr.write("cast wallet import did not prompt as expected\n")
    raise SystemExit(1)
PYEOF
    then
        log_error "Failed to import the withdrawal key into a temporary keystore."
        return 1
    fi

    ( umask 077; printf '%s' "$wallet_password" > "$password_file" )
    chmod 600 "$password_file"

    # Current cast writes the keystore as <keystore-dir>/<account-name> (with
    # no .json suffix). Accept that canonical path first, and keep a generic
    # single-file fallback for older/future naming schemes.
    local keystore_path="$keystore_dir/$account_name"
    if [[ ! -f "$keystore_path" ]]; then
        keystore_path=$(find "$keystore_dir" -maxdepth 1 -type f ! -name "$(basename "$password_file")" -print -quit 2>/dev/null || true)
    fi
    if [[ -z "$keystore_path" || ! -f "$keystore_path" ]]; then
        log_error "Temporary keystore import completed but no keystore file was found."
        return 1
    fi

    printf '%s\n' "$keystore_path"
}

# =============================================================================
# SIGNERS AND WAITING
# =============================================================================

# Prints the beacon node's row for a validator (index or pubkey) as JSON.
fetch_validator() {
    curl -sf --max-time 15 "$1/eth/v1/beacon/states/head/validators/$2" 2>/dev/null |
        python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin)["data"]))' 2>/dev/null
}

# wait_for_credentials <beacon_url> <index|pubkey> <prefix regex> <minutes>
# Looks every 12 seconds. Returns 3 if the credentials never matched.
wait_for_credentials() {
    local tries=$((10#$4 * 5)) cred
    log_info "Waiting up to $4 minute(s) for the beacon chain..."
    while true; do
        cred=$(fetch_validator "$1" "$2" |
            python3 -c 'import json, sys; print(json.load(sys.stdin)["validator"]["withdrawal_credentials"])' 2>/dev/null) || cred=""
        [[ "$cred" =~ ^$3 ]] && return 0
        ((tries > 0)) || return 3
        tries=$((tries - 1))
        sleep 12
    done
}

wait_for_switch() {
    local beacon_url="$1" pubkey="$2" minutes="$3" tx_hash="${4:-}"
    if wait_for_credentials "$beacon_url" "$pubkey" 0x02 "$minutes"; then
        log_info "The validator's credentials now read 0x02 (compounding)."
        return 0
    fi
    log_warn "The credentials do not read 0x02 yet. Rerunning checks again."
    if [[ -n "$tx_hash" ]]; then
        log_warn "Transaction ${tx_hash} was already sent: rerun with --own-wallet (it only waits), so nothing is sent twice."
    fi
    return 3
}

# Menu for a terminal user who gave no signer flag.
choose_signer() {
    local answer=""
    printf "  How do you want to sign?\n"
    printf "    1) My own wallet on another computer (hardware or browser wallet)\n"
    printf "    2) Ledger plugged into this computer\n"
    printf "    3) Trezor plugged into this computer\n"
    printf "    4) Paste the private key here\n"
    # Hidden: a private key pasted here by mistake must not show on screen.
    read -rsp "  Choice [1] (hidden): " answer
    printf "\n"
    case "${answer:-1}" in
        1) SIGNER="own-wallet" ;;
        2) SIGNER="ledger" ;;
        3) SIGNER="trezor" ;;
        4) SIGNER="paste-key" ;;
        *) log_error "Invalid choice. Nothing was sent."; return 1 ;;
    esac
    printf "  Signing with: %s\n" "$SIGNER"
}

# Sets HARDWARE_ARGS to the cast flags of the device account whose address is $1.
find_hardware_account() {
    local expected="$1" err_file="$2" candidate address
    local -a candidates=()
    if [[ -n "$HD_PATH" ]]; then
        candidates=("--mnemonic-derivation-path=$HD_PATH")
    elif [[ -n "$MNEMONIC_INDEX" ]]; then
        candidates=("--mnemonic-index=$MNEMONIC_INDEX")
    else
        for candidate in 0 1 2 3 4 5 6 7 8 9; do
            candidates+=("--mnemonic-index=$candidate")
        done
    fi
    log_info "Reading addresses from the ${SIGNER}..."
    for candidate in "${candidates[@]}"; do
        HARDWARE_ARGS=("--${SIGNER}" "${candidate%%=*}" "${candidate#*=}")
        if ! address=$(cast wallet address "${HARDWARE_ARGS[@]}" 2>"$err_file"); then
            cat "$err_file" >&2
            rm -f "$err_file"
            log_error "Could not read the ${SIGNER}: unlock the device and open the Ethereum app. Nothing was sent."
            log_error "If the wallet is plugged into another computer, use --own-wallet."
            return 1
        fi
        rm -f "$err_file"
        [[ "${address,,}" == "${expected,,}" ]] && return 0
    done
    log_error "No account on the ${SIGNER} has the withdrawal address ${expected}. Nothing was sent."
    log_error "Give its derivation path with --hd-path (or its number with --mnemonic-index)."
    return 1
}

# --own-wallet: never asks for a key and never sends.
hand_off_to_own_wallet() {
    local is_switch="$1" source_address="$2" contract="$3" fee_dec="$4" calldata="$5"
    printf "\n  Nothing is sent from here. Send it from the wallet that holds %s.\n" "$source_address"
    if [[ "$is_switch" == "true" ]]; then
        printf "  Cannot be undone: 0x02 never returns to 0x01. The validator stays active.\n"
        [[ -z "$SWITCH_NOTE" ]] || printf "  %s\n" "$SWITCH_NOTE"
        printf "\n  In the browser (the official route):\n"
        printf "    1. Open https://launchpad.ethereum.org/en/validator-actions\n"
        printf "    2. Connect the wallet that holds the withdrawal address and select the validator.\n"
        printf "    3. In the row \"Upgrade account to compounding\" press \"Upgrade account\", then confirm in the wallet.\n"
    fi
    printf "\n  Or run this on the computer the hardware wallet is plugged into (--trezor for a Trezor):\n"
    printf "    cast send %s --value %swei --data %s --from %s --ledger --rpc-url <YOUR_MAINNET_RPC>\n\n" \
        "$contract" "$fee_dec" "$calldata" "$source_address"
    if [[ "$is_switch" == "true" ]]; then
        printf "  If you already sent it, do not send it again: just leave this waiting.\n"
    fi
}

cmd_consolidate() {
    CONSOLIDATE_OUTCOME="nothing"
    local beacon_url
    beacon_url=$(detect_beacon_url)
    local el_rpc="${EL_RPC:-http://127.0.0.1:8545}"
    local consolidation_contract
    consolidation_contract=$(resolve_consolidation_contract) || return 1

    if [[ -n "${SRC_PUBKEY:-}" || -n "${TGT_PUBKEY:-}" ]]; then
        local pk
        for pk in "${SRC_PUBKEY:-}" "${TGT_PUBKEY:-}"; do
            [[ -z "$pk" ]] && continue
            pk="${pk// /}"
            [[ "$pk" != 0x* ]] && pk="0x${pk}"
            if [[ ! "$pk" =~ ^0x[0-9a-fA-F]{96}$ ]]; then
                log_error "Invalid pubkey format: $pk"
                return 1
            fi
        done
    fi

    printf "
"
    log_info "=== EIP-7251 Validator Consolidation ==="
    printf "
"
    cat <<EOF
  Consolidation merges two validators, moving the source stake into the target.
  After a merge, the source validator exits automatically.
  A self-consolidation (source == target) upgrades the validator's credentials
  (0x01 -> 0x02) and does not exit the validator.

  Prerequisites:
    • Both validators must be active_ongoing. The source needs 0x01 or 0x02
      credentials pointing to an Ethereum address YOU control (it sends the
      TX); a merge target needs 0x02. To upgrade 0x01 to 0x02, pick the same
      validator as source and target.
    • A dynamic fee is paid to the consolidation contract.
    • Signing: --own-wallet (your hardware or browser wallet on another
      computer; nothing is sent from here), --ledger or --trezor (plugged into
      this computer), or --paste-key. --dry-run only prints the fields.

  Chain    : ${CONSOLIDATION_CHAIN}
  Contract : ${consolidation_contract}

EOF

    local tmpfile
    tmpfile=$(mktemp /tmp/vmgr_XXXXXX.json)
    # CALLER_CLEANUP: a script that sources this one has its own files to remove.
    # shellcheck disable=SC2064
    trap "rm -f '$tmpfile'; eval \"\${CALLER_CLEANUP:-}\"" EXIT

    local load_rc=0
    load_local_validators "$tmpfile" || load_rc=$?
    if [[ "$load_rc" -eq 2 ]]; then
        return 1
    elif [[ "$load_rc" -ne 0 ]]; then
        return 0
    fi
    print_local_validators "$tmpfile"

    local src_pubkey="${SRC_PUBKEY:-}"
    local tgt_pubkey="${TGT_PUBKEY:-}"
    if [[ -z "$src_pubkey" ]]; then
        printf "  Enter the SOURCE validator pubkey (it exits only for a merge):\n"
        read -rp "  Source pubkey (0x...): " src_pubkey
    fi
    if [[ -z "$tgt_pubkey" ]]; then
        printf "\n  Enter the TARGET validator pubkey (receives the stake):\n"
        read -rp "  Target pubkey (0x...): " tgt_pubkey
    fi
    printf "\n"

    if [[ -z "$src_pubkey" || -z "$tgt_pubkey" ]]; then
        log_warn "Both pubkeys are required. Aborting."
        return 0
    fi

    # Normalise: ensure 0x prefix, strip spaces
    src_pubkey="${src_pubkey// /}"
    tgt_pubkey="${tgt_pubkey// /}"
    [[ "$src_pubkey" != 0x* ]] && src_pubkey="0x${src_pubkey}"
    [[ "$tgt_pubkey" != 0x* ]] && tgt_pubkey="0x${tgt_pubkey}"

    if ! validate_consolidation_selection "$tmpfile" "$src_pubkey" "$tgt_pubkey"; then
        return 1
    fi

    local is_switch=false
    if [[ "${src_pubkey,,}" == "${tgt_pubkey,,}" ]]; then
        is_switch=true
        log_info "Self-consolidation: upgrading ${src_pubkey} (0x01 -> 0x02 credentials)."
    fi

    local chain_id_hex
    chain_id_hex=$(query_execution_chain_id_hex "$el_rpc") || chain_id_hex="0x0"
    local chain_id_dec
    chain_id_dec=$(python3 -c 'import re, sys; s = sys.argv[1]; print(int(s, 16) if re.fullmatch(r"0x[0-9a-fA-F]+", s) else "")' "$chain_id_hex" 2>/dev/null || true)
    if [[ -z "$chain_id_dec" ]]; then
        log_error "Execution layer returned an invalid chainId: ${chain_id_hex:-empty}"
        return 1
    fi

    # The predeploy has the same address on every network, so check the
    # configured network against the node, not the address.
    if [[ "${CONSOLIDATION_CHAIN,,}" == "mainnet" && "$chain_id_dec" -ne 1 ]]; then
        log_error "CONSOLIDATION_CHAIN is mainnet, which requires chainId 1, but the execution layer reported chainId ${chain_id_dec}. Set CONSOLIDATION_CHAIN and CONSOLIDATION_CONTRACT for the network your node runs."
        return 1
    fi
    if [[ "${CONSOLIDATION_CHAIN,,}" != "mainnet" && "$chain_id_dec" -eq 1 ]]; then
        log_error "CONSOLIDATION_CHAIN is '${CONSOLIDATION_CHAIN}', but the execution layer is mainnet (chainId 1). Nothing was sent."
        return 1
    fi

    log_info "Connected execution chainId: ${chain_id_dec}"

    # EIP-7251 fee getter is selected by zero-length calldata. Fail closed when
    # the RPC/errors are unusable: a zero-value fallback only produces a reverting
    # consolidation transaction while still charging the sender gas.
    local fee_hex fee_rc=0
    fee_hex=$(query_consolidation_fee_hex "$el_rpc" "$consolidation_contract") || fee_rc=$?
    if [[ "$fee_rc" -ne 0 ]]; then
        if [[ "$fee_rc" -eq 2 ]]; then
            log_error "Execution layer returned an invalid consolidation fee. Refusing to submit an underpaid consolidation transaction."
        else
            log_error "Could not query the consolidation fee from the execution layer. Refusing to submit an underpaid consolidation transaction."
        fi
        return 1
    fi

    local fee_dec
    fee_dec=$(python3 -c 'import sys; print(int(sys.argv[1], 16))' "$fee_hex" 2>/dev/null || true)
    if [[ -z "$fee_dec" ]]; then
        log_error "Execution layer returned an invalid consolidation fee: ${fee_hex:-empty}"
        return 1
    fi
    local fee_eth
    fee_eth=$(python3 -c 'import sys; print(f"{int(sys.argv[1]) / 1e18:.8f}")' "$fee_dec" 2>/dev/null || echo "unknown")

    if [[ "$CONSOLIDATE_DRY_RUN" != "true" ]] && _beacon_is_syncing "$beacon_url"; then
        log_error "The beacon node is still syncing, so what it reads may be old. This run sent nothing."
        log_error "Rerun when it is synced. If you already sent the transaction, do not send it again: rerun with --own-wallet."
        return 1
    fi

    if [[ "${src_pubkey,,}" != "${tgt_pubkey,,}" ]]; then
        consolidation_source_ready "$tmpfile" "$src_pubkey" "$beacon_url" || return 1
    fi

    local source_address
    if ! source_address=$(consolidation_source_address "$tmpfile" "$src_pubkey"); then
        log_error "Could not read the source validator's withdrawal address from its credentials."
        return 1
    fi

    # A merge moves the stake to the target's withdrawal credentials, so the
    # two validators must agree on the withdrawal address.
    local target_address=""
    if [[ "${src_pubkey,,}" != "${tgt_pubkey,,}" ]]; then
        if ! target_address=$(consolidation_source_address "$tmpfile" "$tgt_pubkey"); then
            log_error "Could not read the target validator's withdrawal address from its credentials."
            return 1
        fi
        if [[ "$source_address" != "$target_address" ]]; then
            printf "  Withdrawal addresses differ:\n"
            printf "    Source withdrawal: %s\n" "$source_address"
            printf "    Target withdrawal: %s\n" "$target_address"
            printf "  The consolidation moves the stake to the target's withdrawal credentials.\n"
            if [[ "$CONSOLIDATE_DRY_RUN" != "true" && "$AUTO_YES" != "true" ]] &&
                ! confirm_destructive "The source and target withdrawal addresses differ." "The source validator's stake would move to the target's withdrawal address."; then
                log_warn "Aborted."
                return 0
            fi
        fi
    fi

    # Calldata: source_pubkey_bytes (48) + target_pubkey_bytes (48) = 96 bytes total
    local src_hex="${src_pubkey#0x}"
    local tgt_hex="${tgt_pubkey#0x}"
    local calldata="0x${src_hex}${tgt_hex}"

    printf "  Consolidation parameters:
"
    printf "    Source  : %s
" "$src_pubkey"
    printf "    Target  : %s
" "$tgt_pubkey"
    printf "    Sender  : %s (only this address can send it)\n" "$source_address"
    if [[ -n "$target_address" ]]; then
        printf "    Target withdrawal: %s\n" "$target_address"
    fi
    printf "    Chain   : %s
" "$CONSOLIDATION_CHAIN"
    printf "    Contract: %s
" "$consolidation_contract"
    printf "    Fee     : ~%s ETH (%s wei)

" "$fee_eth" "$fee_dec"
    printf "  Calldata: %s

" "$calldata"

    printf "  EIP-7251 transaction fields (send these from your own wallet, e.g. a hardware or browser wallet):\n"
    printf "    From : %s\n" "$source_address"
    printf "    To   : %s\n" "$consolidation_contract"
    # Exact ETH figure: a wallet user may type it, and a rounded-down value reverts.
    local fee_padded
    fee_padded=$(printf '%019d' "$fee_dec")
    printf "    Value: %s wei (%s ETH)\n" "$fee_dec" "${fee_padded::-18}.${fee_padded: -18}"
    printf "    Data : %s\n" "$calldata"
    printf "  The fee changes block by block; a value too low for the current fee reverts the transaction.\n"
    printf "\n"
    local signer="$SIGNER"
    if [[ "$CONSOLIDATE_DRY_RUN" != "true" && -z "$signer" ]]; then
        if [[ -t 0 ]]; then
            choose_signer || return 1
            signer="$SIGNER"
        else
            signer="paste-key"
        fi
    fi

    if [[ "$CONSOLIDATE_DRY_RUN" == "true" || "$signer" == "paste-key" ]]; then
    printf "  Command to run (imports the withdrawal key into a temporary keystore):

"
    printf "    cast wallet import --interactive --keystore-dir <TEMP_DIR> <ACCOUNT_NAME>
"
    printf "    cast send %s \
" "$consolidation_contract"
    printf "      --value %swei \
" "$fee_dec"
    printf "      --data %s \
" "$calldata"
    printf "      --rpc-url %s \
" "$el_rpc"
    printf "      --keystore <TEMP_KEYSTORE> \
"
    printf "      --password-file <TEMP_PASSWORD_FILE>

"
    printf "    Keep <TEMP_PASSWORD_FILE> at mode 600; afterwards remove the temporary
"
    printf "    keystore and its password file: rm -rf <TEMP_DIR> <TEMP_PASSWORD_FILE>

"
        printf "\n"
    fi

    if [[ "$CONSOLIDATE_DRY_RUN" == "true" ]]; then
        log_info "Dry run requested. No keystore import or transaction will be sent."
        return 0
    fi

    if [[ "$signer" == "own-wallet" ]]; then
        hand_off_to_own_wallet "$is_switch" "$source_address" "$consolidation_contract" "$fee_dec" "$calldata"
        CONSOLIDATE_OUTCOME="handed-off"
        [[ "$is_switch" == "true" ]] || return 0
        wait_for_switch "$beacon_url" "$src_pubkey" "${WAIT_MINUTES:-60}" || return $?
        return 0
    fi

    local abort_message="Aborted. Nothing was sent."
    [[ "$signer" != "paste-key" ]] || abort_message="Aborted. Run the temp-keystore flow above manually when ready."
    if [[ "$AUTO_YES" != "true" ]]; then
        if [[ "$is_switch" == "true" ]]; then
            local warning="Cannot be undone: 0x02 never returns to 0x01. The validator stays active."
            [[ -z "$SWITCH_NOTE" ]] || warning+=$'\n  '"$SWITCH_NOTE"
            if ! confirm_destructive "Self-consolidation upgrades ${src_pubkey} from 0x01 to 0x02 credentials." "$warning"; then
                log_warn "$abort_message"
                return 0
            fi
        else
            if ! confirm_destructive "Consolidation permanently exits the source validator."; then
                log_warn "$abort_message"
                return 0
            fi
        fi
    fi

    local -a signer_args=()
    local signer_keystore_dir=""
    if [[ "$signer" == "paste-key" ]]; then
        { set +x; } 2>/dev/null
        local priv_key=""
        read -rsp "  Private key of withdrawal address (hidden; imported into a temp keystore): " priv_key
        printf "\n"
        if [[ -z "$priv_key" ]]; then
            log_warn "No private key provided. Aborting."
            return 0
        fi

        signer_keystore_dir=$(mktemp -d /tmp/vmgr_keystore_XXXXXX) || return 1
        local signer_password_file
        signer_password_file="$signer_keystore_dir/password.txt"
        # shellcheck disable=SC2064
        trap "rm -rf '$tmpfile' '$signer_keystore_dir'; eval \"\${CALLER_CLEANUP:-}\"" EXIT

        local signer_keystore_path
        signer_keystore_path=$(prepare_consolidation_signer "$priv_key" "$signer_keystore_dir" "$signer_password_file") || return 1
        unset priv_key

        local signer_address
        if ! signer_address=$(cast wallet address --keystore "${signer_keystore_path}" --password-file "${signer_password_file}"); then
            log_error "Could not read the address of that key. Nothing was sent."
            return 1
        fi
        if [[ "${signer_address,,}" != "$source_address" ]]; then
            log_error "That key is for ${signer_address}, but the source validator withdraws to ${source_address}."
            log_error "The chain would ignore the request and keep the fee. Nothing was sent."
            return 1
        fi
        signer_args=(--keystore "$signer_keystore_path" --password-file "$signer_password_file")
        log_info "Submitting consolidation transaction via temporary keystore..."
    else
        local -a HARDWARE_ARGS=()
        find_hardware_account "$source_address" "${tmpfile}.err" || return 1
        signer_args=("${HARDWARE_ARGS[@]}" --from "$source_address")
        printf "\n  Check on the device screen before approving:\n"
        printf "    To    : %s (the consolidation contract)\n" "$consolidation_contract"
        printf "    Value : %s wei\n" "$fee_dec"
        printf "    Data  : source pubkey %s\n" "$src_pubkey"
        printf "            followed by target pubkey %s\n" "$tgt_pubkey"
        if [[ "$signer" == "ledger" ]]; then
            printf "  If the device rejects the data, turn on blind signing in the Ethereum app.\n"
        fi
    fi

    local send_output tx_hash receipt_status send_rc=0
    send_output=$(cast send "${consolidation_contract}" \
        --value "${fee_dec}wei" \
        --data "${calldata}" \
        --rpc-url "${el_rpc}" \
        "${signer_args[@]}" \
        --async) || send_rc=$?
    # The key is not needed again: drop it before reading the receipt or waiting.
    if [[ -n "$signer_keystore_dir" ]]; then
        rm -rf "$signer_keystore_dir"
    fi
    if [[ "$send_rc" -ne 0 ]]; then
        log_error "cast send failed. Check the sender's recent transactions before sending again."
        return 1
    fi
    CONSOLIDATE_OUTCOME="sent"
    tx_hash=$(printf '%s\n' "$send_output" | grep -oE '0x[0-9a-fA-F]{64}' | tail -n 1 || true)
    if [[ -z "$tx_hash" ]]; then
        log_error "Could not read the consolidation transaction hash from cast send output. Check the sender's recent transactions before sending again."
        return 1
    fi
    local if_cut="check that transaction"
    [[ "$is_switch" != "true" ]] || if_cut="rerun with --own-wallet (it only waits)"
    log_info "Sent ${tx_hash}. Do not send it again; if this run stops here, ${if_cut}."
    # The JSON receipt's status is 0x1/0x0; the plain field output differs between cast releases.
    if ! receipt_status=$(cast receipt "$tx_hash" --rpc-url "${el_rpc}" --json 2>/dev/null |
        python3 -c 'import json, sys; print(int(json.load(sys.stdin)["status"], 16))' 2>/dev/null); then
        log_error "Sent ${tx_hash}, but could not read its receipt. Check that transaction before sending again."
        return 1
    fi
    if [[ "$receipt_status" != "1" ]]; then
        # shellcheck disable=SC2034 # read by validator_upgrade.sh
        CONSOLIDATE_OUTCOME="nothing"
        log_error "Transaction ${tx_hash} reverted, so no request was made. Only the gas was spent."
        return 1
    fi

    if [[ "$is_switch" == "true" ]]; then
        log_info "Transaction ${tx_hash} succeeded. The beacon chain applies the switch later: check that the credentials read 0x02."
        if [[ -n "$WAIT_MINUTES" ]]; then
            wait_for_switch "$beacon_url" "$src_pubkey" "$WAIT_MINUTES" "$tx_hash" || return $?
        fi
    else
        log_info "Transaction ${tx_hash} succeeded. The beacon chain processes the request later: check the source validator for a pending exit."
    fi
}

# =============================================================================
# INTERACTIVE MENU
# =============================================================================

show_menu() {
    local client
    client=$(detect_client)
    local beacon_url
    beacon_url=$(detect_beacon_url)
    local vc_status
    vc_status=$(systemctl is-active validator 2>/dev/null || echo "inactive")

    printf "\n"
    printf "╔══════════════════════════════════════════════════════╗\n"
    printf "║         Eth2 Quick Start — Validator Manager         ║\n"
    printf "╚══════════════════════════════════════════════════════╝\n\n"
    printf "  Client    : %s\n" "$client"
    printf "  Validator : %s\n" "$vc_status"
    printf "  Beacon    : %s\n\n" "$beacon_url"
    printf "  [1] List local validators\n"
    printf "  [2] Voluntary exit  (irreversible)\n"
    printf "  [3] Consolidate validators  (EIP-7251)\n"
    printf "  [q] Quit\n\n"
    read -rp "  Choice: " choice

    case "$choice" in
        1) "$SCRIPT_DIR/validator_list.sh" ;;
        2) cmd_exit ;;
        3) cmd_consolidate ;;
        q|Q|quit) printf "  Bye.\n"; exit 0 ;;
        *) log_warn "Invalid choice: ${choice}"; show_menu ;;
    esac
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    case "$ACTION" in
        exit)        cmd_exit ;;
        consolidate) cmd_consolidate ;;
        "")          show_menu ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
