#!/bin/bash

# Eth2 Quick Start — Validator Withdrawal Credential Changes
# Generates and optionally submits BLS-to-execution change messages for
# validators that still use 0x00 withdrawal credentials.
#
# Usage:
#   ./install/utils/validator_withdrawal_changes.sh
#   ./install/utils/validator_withdrawal_changes.sh --generate --submit --yes
#   ./scripts/eth2qs.sh validator-withdrawal-changes --generate --submit

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../" && pwd)"

# shellcheck source=../../lib/common_functions.sh
source "$ROOT_DIR/lib/common_functions.sh"
# shellcheck source=../../exports.sh
if [[ -f "$ROOT_DIR/exports.sh" ]]; then
    source "$ROOT_DIR/exports.sh" 2>/dev/null || true
fi
if [[ -f "$ROOT_DIR/config/user_config.env" ]]; then
    # shellcheck source=/dev/null
    source "$ROOT_DIR/config/user_config.env" 2>/dev/null || true
fi

SELECTOR="0x00"
CHAIN="mainnet"
OUT_DIR="$ROOT_DIR/validator_withdrawal_changes"
WITHDRAWAL_ADDRESS=""
VALIDATORS_JSON_FILE=""
MNEMONIC_FILE=""
MNEMONIC_PASSWORD_FILE=""
DEPOSIT_TOOL="auto"
YES=false
GENERATE=false
SUBMIT=false
BEACON_URL_OVERRIDE=""
SELECTED_INDICES=""
SELECTED_WITHDRAWAL_CREDENTIALS=""
GENERATED_OUTPUT_DIR=""
MANIFEST_FILENAME=".eth2qs-withdrawal-manifest"
DRY_RUN=false
FORCE_ONLINE=false
KEY_INDEX=0
ONLY_INDICES=""
# The only deposit CLI release whose prompts deposit_prompt_driver.py knows.
DEPOSIT_CLI_VERSION="1.4.0"

usage() {
    cat <<'USAGE'
Usage: ./install/utils/validator_withdrawal_changes.sh [options]

Options:
  --credential-type <0x00|0x01|0x02|all>
                              Filter the local inventory before taking action.
                              Default: 0x00.
  --validator-index <i[,i]>   Act only on these validator indices (do one first,
                              then the rest). Give the same list to --submit.
  --key-index <n>             Mnemonic key number of the first selected validator
                              (default 0). The rest take n+1, n+2, ... in
                              ascending validator index order. A wrong number is
                              refused by the deposit CLI; nothing is signed.
  --generate                  Generate BLS-to-execution change JSON files.
  --submit                    Submit generated JSON files to the beacon node.
  --yes                       Skip the final confirmation prompt before submit.
  --dry-run                   Print the planned actions without writing or submitting.
  --withdrawal-address <addr> Execution address to write into the change message
                              (mixed-case EIP-55 form, exactly as your wallet shows it).
  --mnemonic-file <path>      File containing the withdrawal mnemonic.
  --validators-json <path>    Use a fixture or captured validator_list --json output.
  --beacon-url <url>          Override the beacon REST API base URL.
  --chain <name>              Signing chain for the deposit CLI (default: mainnet).
  --out-dir <path>            Folder to write generated messages (default: validator_withdrawal_changes/).
  --deposit-tool <auto|deposit|deposit-sh>
                              Select the local deposit CLI launcher.
  --force-online              Allow --generate to run on a networked machine.
                              Default: refuse if a default route is detected.
  --help                      Show this help.

Security model for --generate:
  Needs ethstaker-deposit-cli 1.4.0 exactly; any other version stops before
  the mnemonic is asked for.
  Signing uses your withdrawal mnemonic.  Run on an air-gapped machine, then
  transfer the generated JSON to the online node and submit with --submit.
  --force-online overrides the network check for test/CI environments.
  Mnemonic passphrases are NOT supported: the deposit CLI has no non-argv
  route for --mnemonic_password, which would expose it in process listings.

This helper focuses on BLS-to-execution changes for 0x00 validators.
It shows the local validator inventory, filters by withdrawal credential type,
generates signed change messages with the deposit CLI, and can submit them
to the local beacon node REST API.
USAGE
}

# ---------------------------------------------------------------------------
# Network detection — used by the online guard in generate_changes().
# Fail-safe: returns 0 (online) unless a default-route lookup positively
# confirms the machine has no default route on either IP family.
# ---------------------------------------------------------------------------
_is_networked() {
    if ! command -v ip &>/dev/null; then
        return 0  # ip(8) absent — cannot determine; assume online
    fi
    local route_output route_rc=0
    route_output=$(ip route show default 2>/dev/null) || route_rc=$?
    if [[ "$route_rc" -ne 0 ]]; then
        return 0  # lookup failed — cannot confirm offline; assume online
    fi
    if [[ -n "$route_output" ]]; then
        return 0  # IPv4 default route present
    fi
    route_rc=0
    route_output=$(ip -6 route show default 2>/dev/null) || route_rc=$?
    if [[ "$route_rc" -ne 0 ]]; then
        return 0  # lookup failed — cannot confirm offline; assume online
    fi
    if [[ -n "$route_output" ]]; then
        return 0  # IPv6 default route present
    fi
    return 1  # no default route on either family
}

# ---------------------------------------------------------------------------
# EIP-55 address checksum computation.
# Tries cast(1) (Foundry) first, then falls back to an embedded pure-Python
# Keccak-256 that works on stock Python 3 without extra packages.
# Outputs the checksummed form on stdout, or exits non-zero on failure.
# ---------------------------------------------------------------------------
_eip55_checksum() {
    local addr="$1"
    if command -v cast &>/dev/null; then
        local cast_checksum=""
        # Newer Foundry releases spell this "to-checksum"; older ones only accept
        # "--to-checksum-address". Try both, keep only a well-formed address, and
        # fall back to the embedded implementation on any miss.
        cast_checksum=$(cast to-checksum "$addr" 2>/dev/null) || cast_checksum=""
        if [[ ! "$cast_checksum" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
            cast_checksum=$(cast --to-checksum-address "$addr" 2>/dev/null) || cast_checksum=""
        fi
        if [[ "$cast_checksum" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
            printf '%s\n' "$cast_checksum"
            return 0
        fi
    fi
    # Embedded pure-Python Keccak-256 for EIP-55 (pre-NIST Keccak, not SHA3)
    python3 - "$addr" <<'PYEOF'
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

# ---------------------------------------------------------------------------
# Triple withdrawal-address verification (called at input, in generated JSON,
# and before submit POST).  Never prints a "correct" form for a bad address —
# the user must re-verify independently.
# ---------------------------------------------------------------------------
_verify_withdrawal_address() {
    local addr="$1"
    local label="${2:-Withdrawal address}"

    # Pass 1: format
    if ! [[ "$addr" =~ ^0x[0-9a-fA-F]{40}$ ]]; then
        log_error "$label is not a valid Ethereum address: '$addr'"
        log_error "  Must be 0x followed by exactly 40 hexadecimal characters."
        return 1
    fi
    if [[ "$addr" =~ ^0x0{40}$ ]]; then
        log_error "$label is the zero address. Funds sent there are lost."
        return 1
    fi

    # Pass 2: compute EIP-55 checksum
    local checksum
    checksum=$(_eip55_checksum "$addr") || {
        log_error "EIP-55 checksum computation failed for '$addr'."
        return 1
    }
    if [[ -z "$checksum" ]]; then
        log_error "EIP-55 checksum returned empty. Ensure cast (Foundry) or Python 3 is available."
        return 1
    fi

    # Pass 3: compare (all-lowercase input is accepted; mixed-case must match EIP-55 exactly)
    local addr_lower="${addr,,}"
    if [[ "$addr" != "$addr_lower" && "$addr" != "$checksum" ]]; then
        log_error "$label has an incorrect EIP-55 checksum."
        log_error "  Re-verify the address from an independent source before proceeding."
        return 1
    fi

    log_info "$label (EIP-55 verified): $checksum"
    return 0
}

# An address the user typed or pasted must carry its EIP-55 checksum, as the
# official deposit CLI requires: without it a mistyped character cannot be
# noticed, and this script checksums the address before handing it to the CLI.
# (Change files written by the CLI hold lowercase addresses, so the check above
# still accepts those.)
_verify_typed_address() {
    local addr="$1"
    local label="$2"

    _verify_withdrawal_address "$addr" "$label" || return 1

    if [[ "$addr" != "$(_eip55_checksum "$addr")" ]]; then
        log_error "$label has no EIP-55 checksum (all one letter case)."
        log_error "  Paste the mixed-case address exactly as your wallet shows it."
        return 1
    fi
}

load_inventory_json() {
    if [[ -n "$VALIDATORS_JSON_FILE" ]]; then
        cat "$VALIDATORS_JSON_FILE"
        return
    fi
    if [[ ! -x "$SCRIPT_DIR/validator_list.sh" ]]; then
        log_error "validator_list.sh not found or not executable at $SCRIPT_DIR"
        return 1
    fi
    "$SCRIPT_DIR/validator_list.sh" --json
}

filter_inventory_json() {
    local input_file="$1"
    local output_file="$2"
    local selector="$3"

    python3 - "$input_file" "$output_file" "$selector" "${4:-}" <<'PYEOF'
import json, sys

input_path, output_path, selector, only = sys.argv[1:5]
with open(input_path) as fh:
    raw = json.load(fh)

validators = raw.get('validators', [])
selected = []
selector = selector.lower()
allowed = {s.strip().lower() for s in selector.split(',') if s.strip()}
if not allowed:
    allowed = {'all'}

for item in validators:
    cred = item.get('validator', {}).get('withdrawal_credentials', '') or ''
    cred_type = cred[:4].lower() if cred.startswith('0x') and len(cred) >= 4 else 'unknown'
    if 'all' not in allowed and cred_type not in allowed:
        continue
    row = dict(item)
    row['withdrawal_credential_type'] = cred_type
    selected.append(row)

if only:
    wanted = set(only.split(','))
    selected = [row for row in selected if str(row.get('index')) in wanted]
    missing = wanted - {str(row.get('index')) for row in selected}
    if missing:
        sys.exit('--validator-index not in the selected validators: ' + ', '.join(sorted(missing)))
# Key numbers are handed out in ascending validator index order.
selected.sort(key=lambda row: int(row['index']) if str(row.get('index', '')).isdigit() else 0)

raw['validators'] = selected
with open(output_path, 'w') as fh:
    json.dump(raw, fh, indent=2)
    fh.write('\n')
PYEOF
}

skip_already_0x01_validators() {
    local selected_file="$1"
    local keep_indices="${2:-}"
    local skipped_lines
    skipped_lines=$(python3 - "$selected_file" "$keep_indices" <<'PYEOF'
import json, sys
path, keep_csv = sys.argv[1:3]
keep = {token.strip() for token in keep_csv.split(',') if token.strip()}
with open(path) as fh:
    raw = json.load(fh)
rows = raw.get('validators', [])
kept = []
skipped = []
for row in rows:
    validator = row.get('validator', {}) if isinstance(row, dict) else {}
    cred = validator.get('withdrawal_credentials', '') if isinstance(validator, dict) else ''
    if not isinstance(cred, str):
        cred = ''
    if cred.lower().startswith('0x01') and str(row.get('index', '?')) not in keep:
        tail = cred[-40:]
        if len(cred) >= 66 and all(c in '0123456789abcdefABCDEF' for c in tail):
            address = '0x' + tail
        else:
            address = cred
        skipped.append((str(row.get('index', '?')), address))
    else:
        kept.append(row)
if skipped:
    raw['validators'] = kept
    with open(path, 'w') as fh:
        json.dump(raw, fh, indent=2)
        fh.write('\n')
for idx, address in skipped:
    print(f"{idx}\t{address}")
PYEOF
)
    local idx address
    while IFS=$'\t' read -r idx address; do
        [[ -n "$idx" ]] || continue
        log_info "Validator $idx is already 0x01 (withdrawal address $address); skipping."
    done <<< "$skipped_lines"
}

list_json_files() {
    local data_dir="$1"
    if [[ ! -d "$data_dir" ]]; then
        return 0
    fi
    find "$data_dir" -maxdepth 1 -type f -name '*.json' | sort
}

write_generation_manifest() {
    local target_dir="$1"
    local manifest_path="$target_dir/$MANIFEST_FILENAME"

    python3 - "$manifest_path" "$CHAIN" "$SELECTOR" "$SELECTED_INDICES" "$SELECTED_WITHDRAWAL_CREDENTIALS" "$WITHDRAWAL_ADDRESS" <<'PYEOF'
import json, os, sys
from datetime import datetime, timezone

manifest_path, chain, selector, selected_indices, selected_credentials, withdrawal_address = sys.argv[1:7]
# Record the files the deposit CLI actually wrote, by globbing the staging dir
# (this runs right after generation). The real staking-deposit-cli emits a
# single timestamped bls_to_execution_change-<epoch>.json for ALL validators,
# not one file per index -- reconstructing per-index names here would never
# match at submit time and would abort the whole flow.
target_dir = os.path.dirname(manifest_path) or '.'
manifest_name = os.path.basename(manifest_path)
expected_files = sorted(
    entry for entry in os.listdir(target_dir)
    if entry.endswith('.json') and entry != manifest_name
)
manifest = {
    'generated_at_utc': datetime.now(timezone.utc).isoformat().replace('+00:00', 'Z'),
    'tool': 'validator_withdrawal_changes',
    'chain': chain,
    'selector': selector,
    'validator_indices': selected_indices,
    'withdrawal_credentials': selected_credentials,
    'withdrawal_address': withdrawal_address,
    'expected_files': expected_files,
}
with open(manifest_path, 'w') as fh:
    json.dump(manifest, fh, indent=2, sort_keys=True)
    fh.write('\n')
PYEOF
}

validate_submission_manifest() {
    local input_dir="$1"
    local manifest_path="$input_dir/$MANIFEST_FILENAME"

    if [[ ! -f "$manifest_path" ]]; then
        log_error "Missing generation manifest in $input_dir. Run --generate first and submit from the generated staging directory."
        log_error "The manifest is the hidden file $MANIFEST_FILENAME; copying folder/* leaves it behind."
        return 1
    fi

    python3 - "$manifest_path" "$SELECTOR" "$CHAIN" "$SELECTED_INDICES" "$SELECTED_WITHDRAWAL_CREDENTIALS" "$WITHDRAWAL_ADDRESS" "$input_dir" <<'PYEOF'
import json, os, sys

manifest_path, selector, chain, selected_indices, selected_credentials, withdrawal_address, input_dir = sys.argv[1:8]
with open(manifest_path) as fh:
    manifest = json.load(fh)

errors = []
expected = {
    'chain': chain,
    'selector': selector,
    'validator_indices': selected_indices,
    'withdrawal_credentials': selected_credentials,
}
if withdrawal_address:
    expected['withdrawal_address'] = withdrawal_address
for key, value in expected.items():
    if str(manifest.get(key, '')) != str(value):
        errors.append(f"{key} mismatch: manifest={manifest.get(key, '')!r} current={value!r}")

expected_files = sorted(manifest.get('expected_files', []))
actual_files = sorted(
    entry for entry in os.listdir(input_dir)
    if entry.endswith('.json') and entry != os.path.basename(manifest_path)
)
if expected_files != actual_files:
    errors.append(f"file set mismatch: expected={expected_files!r} actual={actual_files!r}")

if errors:
    for error in errors:
        sys.stderr.write(error + '\n')
    sys.exit(1)
PYEOF
}

format_command() {
    printf '%q ' "$@"
    printf '\n'
}

cleanup_stale_staging_dirs() {
    if [[ ! -d "$OUT_DIR" ]]; then
        return 0
    fi

    local removed=0
    while IFS= read -r -d '' dir; do
        rm -rf "$dir"
        removed=$((removed + 1))
    done < <(find "$OUT_DIR" -mindepth 1 -maxdepth 1 -type d -name 'run-*' -mtime +7 -print0 2>/dev/null || true)

    if [[ "$removed" -gt 0 ]]; then
        log_info "Removed $removed stale staging director$( [[ "$removed" -eq 1 ]] && echo 'y' || echo 'ies' )."
    fi
}

print_inventory_table() {
    local data_file="$1"
    python3 - "$data_file" <<'PYEOF'
import json, sys

with open(sys.argv[1]) as fh:
    raw = json.load(fh)

rows = raw.get('validators', [])
if not rows:
    print('  No matching validators found.')
    sys.exit(0)

hdr = f"{'Index':<12} {'Public Key':<98} {'Status':<22} {'Balance (ETH)':<16} {'WCred'}"
print()
print(hdr)
print('-' * len(hdr))
for v in rows:
    idx = v.get('index', '?')
    pubkey = v.get('validator', {}).get('pubkey', '?')
    status = v.get('status', '?')
    bal = int(v.get('balance', 0)) / 1e9
    cred = v.get('validator', {}).get('withdrawal_credentials', '') or ''
    cred_type = cred[:4].lower() if cred.startswith('0x') and len(cred) >= 4 else v.get('withdrawal_credential_type', 'unknown')
    print(f"{idx:<12} {pubkey:<98} {status:<22} {bal:<16.6f} {cred_type}")
print('-' * len(hdr))
print(f"  {len(rows)} validator(s)")
print()
PYEOF
}

detect_deposit_launcher() {
    case "$DEPOSIT_TOOL" in
        deposit)
            if command -v deposit >/dev/null 2>&1; then
                printf '%s\n' deposit
                return 0
            fi
            ;;
        deposit-sh)
            if command -v deposit.sh >/dev/null 2>&1; then
                printf '%s\n' deposit.sh
                return 0
            fi
            ;;
        auto)
            if command -v deposit.sh >/dev/null 2>&1; then
                printf '%s\n' deposit.sh
                return 0
            fi
            if command -v deposit >/dev/null 2>&1; then
                printf '%s\n' deposit
                return 0
            fi
            ;;
        *)
            log_error "Unknown deposit tool selection: $DEPOSIT_TOOL"
            return 1
            ;;
    esac

    return 1
}

require_deposit_cli_version() {
    local launcher="$1" reported=""
    reported=$("$launcher" --version 2>&1 </dev/null) || reported=""
    if ! grep -qE "version ${DEPOSIT_CLI_VERSION//./\\.}[[:space:]]*$" <<<"$reported"; then
        log_error "This helper needs ethstaker-deposit-cli $DEPOSIT_CLI_VERSION; it answers that release's prompts one by one."
        log_error "$launcher --version reported: $(tail -n 1 <<<"${reported:-nothing}")"
        return 1
    fi
}

read_file_or_prompt() {
    local label="$1"
    local path="$2"
    local prompt_hidden="${3:-false}"
    local value=""

    if [[ -n "$path" ]]; then
        if [[ ! -f "$path" ]]; then
            log_error "$label file not found: $path" >&2
            return 1
        fi
        if [[ -L "$path" ]]; then
            log_error "Refusing to read $label from a symlink: $path" >&2
            return 1
        fi
        local mode
        if ! mode="$(stat -c '%a' "$path" 2>/dev/null)"; then
            log_error "Could not determine permissions of $label file: $path" >&2
            return 1
        fi
        if [[ $((8#$mode & 8#077)) -ne 0 ]]; then
            log_error "$label file is accessible by group/others (mode $mode); chmod 600 $path first" >&2
            return 1
        fi
        value="$(tr '\r\n' '  ' < "$path")"
    else
        printf '  %s: ' "$label" >&2
        if [[ "$prompt_hidden" == "true" ]]; then
            read -rs value || true
            printf '\n' >&2
        else
            read -r value || true
        fi
    fi

    if [[ -z "$value" ]]; then
        log_error "$label is required." >&2
        return 1
    fi

    printf '%s\n' "$value"
}

generate_changes() {
    # A traced run (bash -x) would print the mnemonic.
    { set +x; } 2>/dev/null

    # --- Online guard: refuse to sign on a networked machine by default ---
    if [[ "$FORCE_ONLINE" != true ]] && _is_networked; then
        log_error "Refusing to generate signed BLS-to-execution messages on a networked machine."
        log_error "Signing uses your withdrawal mnemonic. Run on an air-gapped machine, then"
        log_error "transfer the generated JSON to the online node and use --submit there."
        log_error "To override (test/CI only): pass --force-online"
        return 1
    fi

    # --- Passphrase guard: staking-deposit-cli only accepts --mnemonic_password
    # on argv, which exposes it in /proc/<pid>/cmdline and ps. ---
    if [[ -n "$MNEMONIC_PASSWORD_FILE" ]]; then
        log_error "Mnemonic passphrases are not supported."
        log_error "The staking-deposit-cli only accepts --mnemonic_password on the command"
        log_error "line, which would expose the passphrase in /proc/<pid>/cmdline and ps."
        log_error "Use a passphrase-free withdrawal mnemonic, or run the deposit CLI manually."
        return 1
    fi

    local launcher
    launcher=$(detect_deposit_launcher) || {
        log_error "Deposit CLI not found: put ethstaker-deposit-cli $DEPOSIT_CLI_VERSION ('deposit') on PATH."
        return 1
    }
    require_deposit_cli_version "$launcher" || return 1

    if [[ -z "$WITHDRAWAL_ADDRESS" ]]; then
        log_error "--withdrawal-address is required when generating BLS-to-execution changes."
        return 1
    fi

    # The CLI accepts only the EIP-55 checksummed spelling.
    local address
    address=$(_eip55_checksum "$WITHDRAWAL_ADDRESS") || return 1

    local mnemonic
    mnemonic=$(read_file_or_prompt "Withdrawal mnemonic" "$MNEMONIC_FILE" true) || return 1

    cleanup_stale_staging_dirs

    local target_dir="$OUT_DIR"
    if [[ -d "$OUT_DIR" ]] && find "$OUT_DIR" -maxdepth 1 -type f -name '*.json' -print -quit | grep -q .; then
        target_dir="$(mktemp -d "$OUT_DIR/run-XXXXXX")"
        log_info "Using fresh staging directory: $target_dir"
    fi
    ( umask 077; mkdir -p "$target_dir" )
    GENERATED_OUTPUT_DIR="$target_dir"

    # The CLI writes into a bls_to_execution_changes/ subfolder. Sign in a
    # private folder and move the result up only when the whole run succeeded,
    # so an interrupted run leaves nothing that --submit would pick up.
    local stage
    stage="$(mktemp -d "$target_dir/.signing-XXXXXX")"

    local args=(--language english)
    if [[ "$FORCE_ONLINE" == true ]]; then
        args+=(--ignore_connectivity)
    fi
    args+=(
        generate-bls-to-execution-change
        --bls_to_execution_changes_folder="$stage"
        --chain="$CHAIN"
        --validator_start_index="$KEY_INDEX"
        --validator_indices="$SELECTED_INDICES"
        --bls_withdrawal_credentials_list="$SELECTED_WITHDRAWAL_CREDENTIALS"
        --withdrawal_address="$address"
    )

    log_info "Generating BLS-to-execution changes with $launcher"
    log_info "Validator indices $SELECTED_INDICES, key numbers from $KEY_INDEX, withdrawal address $address"
    # The mnemonic goes to the driver on fd 3 and from there to the CLI's own
    # prompt: never on a command line, and never back to the screen.
    local signed=true
    ( umask 077
      python3 "$SCRIPT_DIR/deposit_prompt_driver.py" "$address" "$launcher" "${args[@]}" \
          3< <(printf '%s\n' "$mnemonic")
    ) || signed=false
    if [[ "$signed" == true ]]; then
        mv "$stage"/bls_to_execution_changes/*.json "$target_dir/" || signed=false
    fi
    rm -rf "$stage"
    if [[ "$signed" != true ]]; then
        log_error "Nothing was signed."
        return 1
    fi
    _validate_change_files "$target_dir" "$SELECTED_INDICES" "$WITHDRAWAL_ADDRESS" || return 1
    write_generation_manifest "$target_dir" || return 1
}

preview_generation() {
    local launcher="$1"
    local target_dir_hint="$2"

    log_info "Dry run: generation is disabled, but the planned command is:"
    if [[ -n "$launcher" ]]; then
        format_command "$launcher" --language english \
            generate-bls-to-execution-change \
            --bls_to_execution_changes_folder="$target_dir_hint" \
            --chain="$CHAIN" \
            --validator_start_index="$KEY_INDEX" \
            --validator_indices="$SELECTED_INDICES" \
            --bls_withdrawal_credentials_list="$SELECTED_WITHDRAWAL_CREDENTIALS" \
            --withdrawal_address="$WITHDRAWAL_ADDRESS"
        log_info "  (the mnemonic is typed into the CLI's own prompt, not passed on the command line)"
    else
        log_warn "Deposit CLI not found; install deposit.sh or deposit before generating for real."
    fi
}

# Print every unique to_execution_address found in a generated change file.
# Fails if any record is malformed or lacks an address, so callers never
# validate only the first message of a multi-validator batch.
_file_change_addresses() {
    local file="$1"
    python3 - "$file" <<'PYEOF'
import json, sys

with open(sys.argv[1]) as fh:
    d = json.load(fh)
items = d if isinstance(d, list) else [d]
if not isinstance(items, list) or not items:
    sys.exit(1)
addresses = []
seen = set()
for item in items:
    msg = item.get("message", item) if isinstance(item, dict) else None
    if not isinstance(msg, dict):
        sys.exit(1)
    addr = msg.get("to_execution_address", "")
    if not isinstance(addr, str) or not addr:
        sys.exit(1)
    if addr not in seen:
        seen.add(addr)
        addresses.append(addr)
for addr in addresses:
    print(addr)
PYEOF
}

# Print every validator_index found in a generated change file. Fails without
# printing anything if any record is malformed or lacks an index, so submit
# never validates only a prefix of a multi-validator batch.
_file_change_indices() {
    local file="$1"
    python3 - "$file" <<'PYEOF'
import json, sys

with open(sys.argv[1]) as fh:
    d = json.load(fh)
items = d if isinstance(d, list) else [d]
if not isinstance(items, list) or not items:
    sys.exit(1)
indices = []
for item in items:
    msg = item.get("message", item) if isinstance(item, dict) else None
    if not isinstance(msg, dict):
        sys.exit(1)
    idx = msg.get("validator_index")
    if isinstance(idx, bool) or idx is None:
        sys.exit(1)
    idx = str(idx).strip()
    if not idx:
        sys.exit(1)
    indices.append(idx)
for idx in indices:
    print(idx)
PYEOF
}

# Verify every record in every change file matches the expected withdrawal
# address and that the files cover the expected validator indices exactly once.
# Shared by generate and submit so a partial batch can never be reported as
# successful or POSTed.
_validate_change_files() {
    local input_dir="$1"
    local expected_indices_csv="$2"
    local expected_address="$3"

    if [[ -z "$expected_address" ]]; then
        log_error "No withdrawal address available to validate generated change files."
        return 1
    fi

    mapfile -t files < <(list_json_files "$input_dir")
    if [[ ${#files[@]} -eq 0 ]]; then
        log_error "No JSON files found in $input_dir"
        return 1
    fi

    local -a expected_indices=()
    local -a raw_expected=()
    local token existing
    if [[ -z "$expected_indices_csv" ]]; then
        log_error "No validator indices available to validate generated change files."
        return 1
    fi
    IFS=',' read -r -a raw_expected <<< "$expected_indices_csv"
    for token in "${raw_expected[@]}"; do
        token="${token//[[:space:]]/}"
        if [[ -z "$token" ]]; then
            log_error "Empty validator index in selection '$expected_indices_csv'. Aborting."
            return 1
        fi
        for existing in "${expected_indices[@]}"; do
            if [[ "$existing" == "$token" ]]; then
                log_error "Duplicate validator index $token in selection '$expected_indices_csv'. Aborting."
                return 1
            fi
        done
        expected_indices+=("$token")
    done
    if [[ ${#expected_indices[@]} -eq 0 ]]; then
        log_error "No validator indices available to validate generated change files."
        return 1
    fi

    local -a observed_indices=()
    local file file_addr file_idx expected_idx matched seen found
    for file in "${files[@]}"; do
        local -a file_addrs=()
        mapfile -t file_addrs < <(_file_change_addresses "$file" 2>/dev/null || true)
        if [[ ${#file_addrs[@]} -eq 0 ]]; then
            log_error "Cannot read to_execution_address from $(basename "$file"). Aborting."
            return 1
        fi
        for file_addr in "${file_addrs[@]}"; do
            _verify_withdrawal_address "$file_addr" "$(basename "$file") to_execution_address" || {
                log_error "Address check failed in generated file. Aborting submission."
                return 1
            }
            if [[ "${file_addr,,}" != "${expected_address,,}" ]]; then
                log_error "$(basename "$file") to_execution_address $file_addr does not match manifest withdrawal_address ($expected_address). Aborting."
                return 1
            fi
        done

        local -a file_indices=()
        mapfile -t file_indices < <(_file_change_indices "$file" 2>/dev/null || true)
        if [[ ${#file_indices[@]} -eq 0 ]]; then
            log_error "Cannot read validator_index from $(basename "$file"). Aborting."
            return 1
        fi
        for file_idx in "${file_indices[@]}"; do
            matched=0
            for expected_idx in "${expected_indices[@]}"; do
                if [[ "$expected_idx" == "$file_idx" ]]; then
                    matched=1
                    break
                fi
            done
            if [[ "$matched" -eq 0 ]]; then
                log_error "$(basename "$file") validator_index $file_idx is not in manifest selection $expected_indices_csv. Aborting."
                return 1
            fi
            for seen in "${observed_indices[@]}"; do
                if [[ "$seen" == "$file_idx" ]]; then
                    log_error "Duplicate validator_index $file_idx in generated change files. Aborting."
                    return 1
                fi
            done
            observed_indices+=("$file_idx")
        done
    done

    for expected_idx in "${expected_indices[@]}"; do
        found=0
        for seen in "${observed_indices[@]}"; do
            if [[ "$seen" == "$expected_idx" ]]; then
                found=1
                break
            fi
        done
        if [[ "$found" -eq 0 ]]; then
            log_error "Manifest validator_index $expected_idx is missing from generated change files. Aborting."
            return 1
        fi
    done
}

preview_submission() {
    local input_dir="$1"
    local beacon_url="$2"

    if [[ -z "$beacon_url" ]]; then
        log_warn "Dry run: beacon URL is empty, submission cannot be previewed."
        return 0
    fi

    mapfile -t files < <(list_json_files "$input_dir")
    if [[ ${#files[@]} -eq 0 ]]; then
        if [[ -n "$SELECTED_INDICES" ]]; then
            log_info "Dry run: submission would POST the file generation writes for validators $SELECTED_INDICES:"
            printf '  %s\n' "bls_to_execution_change-<time>.json"
        else
            log_warn "Dry run: no JSON files are available to submit."
        fi
        return 0
    fi

    log_info "Dry run: submission would POST these files to ${beacon_url}/eth/v1/beacon/pool/bls_to_execution_changes:"
    local file
    for file in "${files[@]}"; do
        local preview_addrs=""
        local -a file_addrs=()
        mapfile -t file_addrs < <(_file_change_addresses "$file" 2>/dev/null || true)
        if [[ ${#file_addrs[@]} -gt 0 ]]; then
            preview_addrs=$(printf '%s, ' "${file_addrs[@]}")
            preview_addrs="${preview_addrs%, }"
        fi
        printf '  %s%s\n' "$(basename "$file")" "${preview_addrs:+  → to_execution_address: $preview_addrs}"
    done
}

_parse_submission_failures() {
    local response_file="$1"
    local change_file="$2"
    python3 - "$response_file" "$change_file" <<'PYEOF'
import json, sys

response_path, change_path = sys.argv[1:3]
try:
    with open(response_path) as fh:
        body = json.load(fh)
except Exception:
    sys.exit(1)
try:
    with open(change_path) as fh:
        changes = json.load(fh)
except Exception:
    sys.exit(1)
items = changes if isinstance(changes, list) else [changes]
indices = []
for item in items:
    msg = item.get('message', item) if isinstance(item, dict) else None
    if not isinstance(msg, dict):
        sys.exit(1)
    idx = msg.get('validator_index')
    if idx is None or isinstance(idx, bool):
        sys.exit(1)
    indices.append(str(idx).strip())

failures = None
if isinstance(body, list):
    failures = body
elif isinstance(body, dict):
    for key in ('failures', 'errors', 'rejected'):
        if isinstance(body.get(key), list):
            failures = body[key]
            break
    if failures is None and isinstance(body.get('data'), list):
        failures = body['data']
    if failures is None and body and all(str(k).isdigit() for k in body):
        failures = [{'index': k, 'message': v} for k, v in body.items()]
if not isinstance(failures, list) or not failures:
    sys.exit(1)

rejected = {}
index_set = set(indices)
for entry in failures:
    if not isinstance(entry, dict):
        sys.exit(1)
    reason = entry.get('message') or entry.get('reason') or entry.get('error')
    if isinstance(reason, dict):
        reason = reason.get('message') or json.dumps(reason, sort_keys=True)
    if not reason:
        reason = json.dumps(entry, sort_keys=True)
    reason = str(reason).replace('\t', ' ').replace('\n', ' ')
    vidx = entry.get('validator_index')
    if vidx is None and 'index' in entry:
        raw = entry['index']
        try:
            pos = int(raw)
        except (TypeError, ValueError):
            pos = None
        # beacon-APIs spec: "index" is the position in the request array.
        # Prefer positional mapping; only fall back to treating "index" as a
        # validator index when it is not a valid position but is in this batch.
        if pos is not None and 0 <= pos < len(indices):
            vidx = indices[pos]
        elif str(raw).strip() in index_set:
            vidx = str(raw).strip()
        else:
            sys.exit(1)
    if vidx is None or str(vidx).strip() == '' or str(vidx).strip() == '?':
        sys.exit(1)
    vidx = str(vidx).strip()
    # Fail closed if the response references a validator not in this batch.
    if vidx not in index_set:
        sys.exit(1)
    if vidx in rejected:
        rejected[vidx] += '; ' + reason
    else:
        rejected[vidx] = reason

rejected_in_batch = [idx for idx in indices if idx in rejected]
print('ACCEPTED\t%d' % (len(indices) - len(rejected_in_batch)))
for vidx in sorted(rejected, key=lambda x: (not x.isdigit(), int(x) if x.isdigit() else 0, x)):
    print('REJECTED\t%s\t%s' % (vidx, rejected[vidx]))
PYEOF
}

_beacon_is_syncing() {
    local beacon_url="$1"
    local response
    response=$(curl -sf --max-time 10 "$beacon_url/eth/v1/node/syncing" 2>/dev/null || true)
    [[ -n "$response" ]] || return 1
    printf '%s' "$response" | python3 -c '
import json, sys
try:
    payload = json.load(sys.stdin)
except Exception:
    sys.exit(1)
data = payload.get("data", payload) if isinstance(payload, dict) else {}
if isinstance(data, dict) and data.get("is_syncing") is True:
    sys.exit(0)
sys.exit(1)
'
}

submit_changes() {
    local input_dir="$1"
    local beacon_url="$2"

    if [[ -z "$beacon_url" ]]; then
        log_error "Beacon URL is required to submit changes."
        return 1
    fi

    validate_submission_manifest "$input_dir" || return 1

    local manifest_address manifest_indices
    manifest_address=$(python3 - "$input_dir/$MANIFEST_FILENAME" 2>/dev/null <<'PYEOF' || true
import json, sys
with open(sys.argv[1]) as fh:
    print(json.load(fh).get('withdrawal_address', '') or '')
PYEOF
)
    manifest_indices=$(python3 - "$input_dir/$MANIFEST_FILENAME" 2>/dev/null <<'PYEOF' || true
import json, sys
with open(sys.argv[1]) as fh:
    print(json.load(fh).get('validator_indices', '') or '')
PYEOF
)
    if [[ -z "$manifest_address" && -n "$WITHDRAWAL_ADDRESS" ]]; then
        manifest_address="$WITHDRAWAL_ADDRESS"
    fi
    if [[ -z "$manifest_address" ]]; then
        log_error "No withdrawal address in the manifest or --withdrawal-address. Aborting."
        return 1
    fi
    if [[ -z "$manifest_indices" ]]; then
        log_error "No validator indices in the manifest. Aborting."
        return 1
    fi
    if _beacon_is_syncing "$beacon_url"; then
        log_error "Beacon node reports is_syncing=true at $beacon_url/eth/v1/node/syncing."
        log_error "Refusing to submit while the node is still syncing."
        return 1
    fi
    if [[ "$YES" != true ]]; then
        printf '\n' >&2
        local answer=""
        printf '  Submit generated BLS-to-execution changes to %s? [y/N] ' "$beacon_url" >&2
        if ! read -r answer; then
            log_error "Cannot prompt for confirmation: stdin is closed. Re-run with --yes to submit non-interactively." >&2
            return 1
        fi
        case "$answer" in
            y|Y|yes|YES) ;;
            *) log_warn "Submission aborted."; return 0 ;;
        esac
    fi

    # Verify every record's address and index, and that the files cover the
    # manifest selection exactly once, before any POST (3rd checksum point).
    # Sets `files` to the validated list.
    _validate_change_files "$input_dir" "$manifest_indices" "$manifest_address" || return 1

    local file
    local accepted_total=0
    local rejected_total=0
    for file in "${files[@]}"; do
        log_info "Submitting $(basename "$file")"
        local response_file http_code
        response_file=$(mktemp /tmp/vwc_submit_XXXXXX.response)
        http_code=$(curl -sS \
            -X POST \
            -H "Content-Type: application/json" \
            --data-binary "@$file" \
            -o "$response_file" \
            -w '%{http_code}' \
            "$beacon_url/eth/v1/beacon/pool/bls_to_execution_changes" || true)

        local -a record_indices=()
        mapfile -t record_indices < <(_file_change_indices "$file" 2>/dev/null || true)
        local record_count=${#record_indices[@]}

        if [[ "$http_code" =~ ^2[0-9][0-9]$ ]]; then
            accepted_total=$((accepted_total + record_count))
            log_info "Accepted $(basename "$file"): $record_count change(s) into the pool (not yet applied on chain) (HTTP $http_code)"
        else
            local parsed="" parse_rc=0
            parsed=$(_parse_submission_failures "$response_file" "$file" 2>/dev/null) || parse_rc=$?
            if [[ "$parse_rc" -eq 0 && -n "$parsed" ]]; then
                local file_accepted=0 kind a b
                while IFS=$'\t' read -r kind a b; do
                    case "$kind" in
                        ACCEPTED) file_accepted="$a" ;;
                        REJECTED)
                            rejected_total=$((rejected_total + 1))
                            log_error "Rejected validator $a: $b"
                            ;;
                    esac
                done <<< "$parsed"
                accepted_total=$((accepted_total + file_accepted))
                local file_rejected=$((record_count - file_accepted))
                if [[ "$file_accepted" -gt 0 ]]; then
                    log_info "Accepted $(basename "$file"): $file_accepted change(s) into the pool (not yet applied on chain); $file_rejected rejected (HTTP $http_code)"
                else
                    log_error "Beacon rejected $(basename "$file") (HTTP ${http_code:-none}): 0 accepted, $file_rejected rejected."
                fi
            else
                rejected_total=$((rejected_total + record_count))
                log_error "Beacon rejected $(basename "$file") (HTTP ${http_code:-none}): $record_count change(s) rejected."
                if [[ -s "$response_file" ]]; then
                    sed 's/^/  /' "$response_file" >&2
                fi
            fi
        fi
        rm -f "$response_file"
    done

    if [[ "$rejected_total" -gt 0 ]]; then
        log_error "Submission summary: $accepted_total accepted into the pool (not yet applied on chain), $rejected_total rejected."
        return 1
    fi

    log_info "Submission summary: $accepted_total accepted into the pool (not yet applied on chain), 0 rejected."
}

main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --credential-type|--select)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --credential-type" >&2; exit 1; }
                SELECTOR="$1"
                ;;
            --generate)
                GENERATE=true
                ;;
            --submit)
                SUBMIT=true
                ;;
            --dry-run)
                DRY_RUN=true
                ;;
            --yes)
                YES=true
                ;;
            --withdrawal-address|--execution-address|--eth1-withdrawal-address)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --withdrawal-address" >&2; exit 1; }
                WITHDRAWAL_ADDRESS="$1"
                ;;
            --validator-index)
                shift
                [[ $# -gt 0 && "$1" =~ ^[0-9]+(,[0-9]+)*$ ]] || { echo "--validator-index takes indices such as 12 or 12,13" >&2; exit 1; }
                ONLY_INDICES="$1"
                ;;
            --key-index)
                shift
                [[ $# -gt 0 && "$1" =~ ^[0-9]+$ ]] || { echo "--key-index takes a number" >&2; exit 1; }
                KEY_INDEX="$1"
                ;;
            --mnemonic-file)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --mnemonic-file" >&2; exit 1; }
                MNEMONIC_FILE="$1"
                ;;
            --mnemonic-password-file)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --mnemonic-password-file" >&2; exit 1; }
                MNEMONIC_PASSWORD_FILE="$1"
                ;;
            --validators-json)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --validators-json" >&2; exit 1; }
                VALIDATORS_JSON_FILE="$1"
                ;;
            --beacon-url)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --beacon-url" >&2; exit 1; }
                BEACON_URL_OVERRIDE="$1"
                ;;
            --chain)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --chain" >&2; exit 1; }
                CHAIN="$1"
                ;;
            --out-dir)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --out-dir" >&2; exit 1; }
                OUT_DIR="$1"
                ;;
            --deposit-tool)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --deposit-tool" >&2; exit 1; }
                DEPOSIT_TOOL="$1"
                ;;
            --force-online)
                FORCE_ONLINE=true
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                echo "Unknown option: $1" >&2
                usage >&2
                exit 1
                ;;
        esac
        shift
    done

    local inventory_file
    inventory_file=$(mktemp /tmp/vwc_inventory_XXXXXX.json)
    local selected_file
    selected_file=$(mktemp /tmp/vwc_selected_XXXXXX.json)
    # shellcheck disable=SC2064
    trap "rm -f '$inventory_file' '$selected_file'" EXIT

    if ! load_inventory_json > "$inventory_file"; then
        log_error "Unable to load local validator inventory."
        return 1
    fi

    filter_inventory_json "$inventory_file" "$selected_file" "$SELECTOR" "$ONLY_INDICES"

    if [[ "$GENERATE" == true ]]; then
        skip_already_0x01_validators "$selected_file"
    elif [[ "$SUBMIT" == true ]]; then
        local manifest_indices=""
        if [[ -f "$OUT_DIR/$MANIFEST_FILENAME" ]]; then
            manifest_indices=$(python3 - "$OUT_DIR/$MANIFEST_FILENAME" 2>/dev/null <<'PYEOF' || true
import json, sys
with open(sys.argv[1]) as fh:
    print(json.load(fh).get('validator_indices', '') or '')
PYEOF
)
        fi
        skip_already_0x01_validators "$selected_file" "$manifest_indices"
    fi

    local client
    client=$(python3 - "$selected_file" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as fh:
    raw = json.load(fh)
print(raw.get('client', 'unknown'))
PYEOF
)
    local beacon_url
    beacon_url=$(python3 - "$selected_file" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as fh:
    raw = json.load(fh)
print(raw.get('beacon_url', ''))
PYEOF
)
    if [[ -n "$BEACON_URL_OVERRIDE" ]]; then
        beacon_url="$BEACON_URL_OVERRIDE"
    fi

    log_info "Detected consensus client: ${client}"
    log_info "Beacon API: ${beacon_url}"
    log_info "Credential filter: ${SELECTOR}"
    local beacon_query_status
    beacon_query_status=$(python3 - "$selected_file" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as fh:
    raw = json.load(fh)
print(raw.get('beacon_query_status', 'unknown'))
PYEOF
)
    local inventory_snapshot
    inventory_snapshot=$(python3 - "$selected_file" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as fh:
    raw = json.load(fh)
print(raw.get('generated_at_utc', 'unknown'))
PYEOF
)
    log_info "Inventory snapshot: ${inventory_snapshot}"
    if [[ "$beacon_query_status" != "ok" ]]; then
        log_warn "Validator inventory beacon query status: $beacon_query_status"
        log_warn "The snapshot may be incomplete or stale."
    fi

    print_inventory_table "$selected_file"

    local selection_snapshot
    selection_snapshot=$(python3 - "$selected_file" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as fh:
    raw = json.load(fh)
rows = raw.get('validators', [])
indices = []
creds = []
for v in rows:
    idx = str(v.get('index', '')).strip()
    if idx not in ('', 'None', '?'):
        indices.append(idx)
    cred = v.get('validator', {}).get('withdrawal_credentials', '') or ''
    if cred:
        creds.append(cred)
print('|'.join([
    str(len(rows)),
    ','.join(indices),
    ','.join(creds),
]))
PYEOF
)
    local count indices credentials
    IFS='|' read -r count indices credentials <<< "$selection_snapshot"
    if [[ "$count" -eq 0 ]]; then
        log_warn "No validators matched credential filter '$SELECTOR'."
        return 0
    fi
    SELECTED_INDICES="$indices"
    SELECTED_WITHDRAWAL_CREDENTIALS="$credentials"

    if [[ "$GENERATE" != true && "$SUBMIT" != true ]]; then
        log_info "Run again with --generate to create signed messages or --submit to POST existing JSON files."
        return 0
    fi

    # --- Online guard (also enforced inside generate_changes; here we catch --dry-run) ---
    if [[ "$GENERATE" == true ]] && [[ "$FORCE_ONLINE" != true ]] && _is_networked; then
        log_error "Refusing to generate signed BLS-to-execution messages on a networked machine."
        log_error "Signing uses your withdrawal mnemonic. Run on an air-gapped machine, then"
        log_error "transfer the generated JSON to the online node and use --submit there."
        log_error "To override (test/CI only): pass --force-online"
        return 1
    fi

    # Address verification pass 1: validate the user-supplied withdrawal address
    if [[ -n "$WITHDRAWAL_ADDRESS" ]]; then
        _verify_typed_address "$WITHDRAWAL_ADDRESS" "--withdrawal-address" || return 1
    fi

    if [[ "$SELECTOR" != "all" && "$SELECTOR" != "0x00" ]]; then
        log_warn "This helper is intended for 0x00 validators; selection '$SELECTOR' may not require a withdrawal change."
    fi

    if [[ "$DRY_RUN" == true ]]; then
        local launcher=""
        if [[ "$GENERATE" == true ]]; then
            launcher=$(detect_deposit_launcher 2>/dev/null || true)
        fi

        log_info "Dry run: no files will be written or submitted."
        log_info "Would affect ${count} validator(s): ${SELECTED_INDICES}"
        if [[ -n "$beacon_url" ]]; then
            if ! curl -sf --max-time 5 "$beacon_url/eth/v1/node/health" >/dev/null 2>&1; then
                log_warn "Beacon URL does not appear reachable right now: $beacon_url"
            fi
        fi

        if [[ "$GENERATE" == true ]]; then
            local planned_dir="$OUT_DIR"
            if [[ -d "$OUT_DIR" ]] && find "$OUT_DIR" -maxdepth 1 -type f -name '*.json' -print -quit | grep -q .; then
                log_info "Would stage into a fresh run-* directory under $OUT_DIR because JSON files already exist there."
            else
                log_info "Would stage into $planned_dir."
            fi
            preview_generation "$launcher" "$planned_dir"
        fi

        if [[ "$SUBMIT" == true ]]; then
            preview_submission "${GENERATED_OUTPUT_DIR:-$OUT_DIR}" "$beacon_url"
        fi
        return 0
    fi

    if [[ "$GENERATE" == true ]]; then
        generate_changes
        local generated_count
        generated_count=$(list_json_files "${GENERATED_OUTPUT_DIR:-$OUT_DIR}" | wc -l | tr -d ' ')
        if [[ "$generated_count" -eq 0 ]]; then
            log_error "Generation completed but no JSON files were produced."
            return 1
        fi
        log_info "Generated $generated_count JSON file(s) in ${GENERATED_OUTPUT_DIR:-$OUT_DIR}"
    fi

    if [[ "$SUBMIT" == true ]]; then
        submit_changes "${GENERATED_OUTPUT_DIR:-$OUT_DIR}" "$beacon_url"
    fi
}

main "$@"
