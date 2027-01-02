#!/bin/bash

# Eth2 Quick Start — guided 0x00 -> 0x01 -> 0x02 upgrade of an existing validator.
# Resumable: every run reads the validator from the beacon node and does only the
# next step. Exit codes: 0 target reached, 3 waiting on you or the chain (rerun
# to continue), 1 error. Needs no validator keystores on this computer.
#
# Usage: ./scripts/eth2qs.sh credentials upgrade --validator-index N [options]

set -euo pipefail

UPGRADE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Sourcing skips validator_manage.sh's flag parser and sets its defaults, so its
# variables are assigned after this line.
# shellcheck source=./validator_manage.sh
source "$UPGRADE_DIR/validator_manage.sh"

upgrade_usage() {
    cat <<'EOF'
Usage: ./scripts/eth2qs.sh credentials upgrade --validator-index N [options]

Takes one validator from 0x00 to 0x01 to 0x02. Rerun it until it exits 0.
Once the 0x02 switch transaction was sent, rerun with --own-wallet: it only
waits. The other signers would send it again.

  --validator-index <N>          Validator to upgrade (required)
  --withdrawal-address <0x...>   Your execution address (required while 0x00;
                                 later it must match the chain if given)
  --changes-dir <DIR>            Signed change made by credentials change-prepare
  --to <0x01|0x02>               Where to stop (default: 0x02)
  --beacon-url <URL>             Beacon API
  --el-rpc <URL>                 Execution RPC (default: http://127.0.0.1:8545)
  --wait-minutes <N>             How long to wait for the chain (default: 60)
  --yes                          Submit the signed 0x00 change without asking
                                 (the 0x02 switch still asks)
  --own-wallet | --ledger | --trezor | --paste-key
                                 Who signs the 0x02 switch (a terminal asks)
  --mnemonic-index <N>, --hd-path <PATH>
                                 Account on --ledger / --trezor

Exit codes: 0 reached the target, 3 waiting (rerun to continue), 1 error.
EOF
}

VALIDATOR_INDEX=""
WITHDRAWAL_ADDRESS=""
CHANGES_DIR=""
TARGET_TYPE="0x02"
SUBMIT_YES=false
ROW=""
WORK_DIR=""
ORIG_ARGS=()

# Fills V_INDEX, V_PUBKEY, V_TYPE, V_ADDRESS, V_STATUS and V_GWEI from ROW.
parse_row() {
    local fields
    fields=$(python3 -c '
import json, sys
row = json.loads(sys.argv[1])
v = row["validator"]
cred = v["withdrawal_credentials"].lower()
address = "0x" + cred[-40:] if cred[:4] in ("0x01", "0x02") else "none"
print(row["index"], v["pubkey"], cred[:4], address, row["status"], int(row["balance"]))
' "$ROW") || return 1
    # common_functions.sh sets IFS without a space.
    IFS=' ' read -r V_INDEX V_PUBKEY V_TYPE V_ADDRESS V_STATUS V_GWEI <<< "$fields"
}

read_chain() {
    ROW=$(fetch_validator "$BEACON" "$VALIDATOR_INDEX") && parse_row
}

gwei_to_eth() {
    python3 -c 'import sys; print(f"{int(sys.argv[1]) / 1e9:.6f}")' "$1"
}

# Every exit after the first chain read goes through here.
finish() {
    local rc="$1"
    read_chain || log_warn "Could not re-read the validator; showing the last reading."
    printf 'Validator %s: credentials %s, withdrawal address %s, status %s, balance %s ETH\n' \
        "$V_INDEX" "$V_TYPE" "$V_ADDRESS" "$V_STATUS" "$(gwei_to_eth "$V_GWEI")"
    exit "$rc"
}

check_chain_address() {
    if [[ -n "$WITHDRAWAL_ADDRESS" && "${V_ADDRESS,,}" != "${WITHDRAWAL_ADDRESS,,}" ]]; then
        log_error "ADDRESS MISMATCH: the chain has withdrawal address ${V_ADDRESS}, not ${WITHDRAWAL_ADDRESS}."
        finish 1
    fi
}

# The address in a change already waiting in the node's pool, or nothing.
pending_change_address() {
    curl -sf --max-time 15 "${BEACON}/eth/v1/beacon/pool/bls_to_execution_changes" |
        python3 -c '
import json, sys
for item in json.load(sys.stdin)["data"]:
    if str(item["message"]["validator_index"]) == sys.argv[1]:
        print(item["message"]["to_execution_address"])
        break
' "$VALIDATOR_INDEX"
}

print_offline_steps() {
    local rerun="./scripts/eth2qs.sh credentials upgrade" arg chain_flag=""
    for arg in "${ORIG_ARGS[@]}"; do rerun+=" $(printf '%q' "$arg")"; done
    # Written from the beacon node's row: signing needs no keystores on this computer.
    local inventory="withdrawal-inventory-${VALIDATOR_INDEX}.json"
    write_row_file "$inventory"
    [[ "${CONSOLIDATION_CHAIN,,}" == "mainnet" ]] || chain_flag=" --chain $CONSOLIDATION_CHAIN"
    printf '\n  This validator is still 0x00. The change is signed with your mnemonic on an offline computer.\n\n'
    printf '  1. Copy %s (just written here) to the offline computer\n' "$inventory"
    printf '     (deposit tool setup: docs/VALIDATOR_MANAGEMENT.md, "Moving from 0x00 to 0x01", step 3)\n'
    printf '     and run, in this repository:\n'
    printf '       ./scripts/eth2qs.sh credentials change-prepare --validators-json %s --validator-index %s --withdrawal-address %s --out-dir changes-%s --key-index <N>%s\n' \
        "$inventory" "$VALIDATOR_INDEX" "$WITHDRAWAL_ADDRESS" "$VALIDATOR_INDEX" "$chain_flag"
    printf '     <N> is the number of this validator'"'"'s key in your mnemonic (the first key made from it is 0,\n'
    printf '     the next 1, and so on). A wrong number is refused and nothing is signed.\n'
    printf '  2. Copy the whole changes-%s folder back (it has a hidden manifest file) and run:\n' "$VALIDATOR_INDEX"
    printf '       %s --changes-dir changes-%s\n\n' "$rerun" "$VALIDATOR_INDEX"
}

# 0x00 -> 0x01. Returns once the chain reads the new credentials.
step_to_0x01() {
    if [[ -z "$WITHDRAWAL_ADDRESS" ]]; then
        log_error "--withdrawal-address is required while the validator is 0x00."
        finish 1
    fi
    "$UPGRADE_DIR/validator_withdrawal_changes.sh" --check-address \
        --withdrawal-address "$WITHDRAWAL_ADDRESS" || finish 1

    local pending=""
    pending=$(pending_change_address 2>/dev/null) || log_warn "Could not read the node's pool of pending changes."
    if [[ -n "$pending" ]]; then
        if [[ "${pending,,}" != "${WITHDRAWAL_ADDRESS,,}" ]]; then
            log_error "ADDRESS MISMATCH: a pending change for validator $VALIDATOR_INDEX sets ${pending}, not ${WITHDRAWAL_ADDRESS}."
            finish 1
        fi
        log_info "The change to ${WITHDRAWAL_ADDRESS} is already waiting in the pool."
    elif [[ -z "$CHANGES_DIR" ]]; then
        print_offline_steps
        finish 3
    else
        local -a submit_args=(--submit --out-dir "$CHANGES_DIR" --validators-json "$WORK_DIR/row.json"
            --validator-index "$VALIDATOR_INDEX" --withdrawal-address "$WITHDRAWAL_ADDRESS" --beacon-url "$BEACON")
        [[ "$SUBMIT_YES" != "true" ]] || submit_args+=(--yes)
        [[ "${CONSOLIDATION_CHAIN,,}" == "mainnet" ]] || submit_args+=(--chain "$CONSOLIDATION_CHAIN")
        local rc=0
        "$UPGRADE_DIR/validator_withdrawal_changes.sh" "${submit_args[@]}" 2>&1 | tee "$WORK_DIR/submit.log" || rc=$?
        [[ "$rc" -eq 0 ]] || finish 1
        if ! grep -q "Submission summary:" "$WORK_DIR/submit.log"; then
            log_warn "Nothing was submitted."
            finish 3
        fi
    fi

    if ! wait_for_credentials "$BEACON" "$VALIDATOR_INDEX" '0x0[12]' "$WAIT_MINUTES"; then
        log_warn "The chain does not read 0x01 yet. Rerun the same command to keep waiting."
        finish 3
    fi
    read_chain || { log_error "Could not re-read the validator."; exit 1; }
    check_chain_address
}

# 0x01 -> 0x02, through the existing consolidation command.
step_to_0x02() {
    log_info "Balance: $(gwei_to_eth "$V_GWEI") ETH"
    if ((V_GWEI > 32000000000)); then
        SWITCH_NOTE="Switching now: $(gwei_to_eth $((V_GWEI - 32000000000))) ETH (everything above 32) goes into the deposit queue and rejoins the validator's balance; it is not paid to your wallet. To have it paid out first, wait until the sweep pays it (a few days), then run this again."
    fi
    SRC_PUBKEY="$V_PUBKEY"
    TGT_PUBKEY="$V_PUBKEY"
    VALIDATORS_DATA_FILE="$WORK_DIR/row.json"
    write_row_file

    local rc=0
    cmd_consolidate || rc=$?
    case "$rc" in
        0) [[ "$CONSOLIDATE_OUTCOME" != "nothing" ]] || finish 3 ;;
        3) finish 3 ;;
        *)
            [[ "$CONSOLIDATE_OUTCOME" != "sent" ]] ||
                log_warn "A transaction was sent: rerun with --own-wallet (it only waits), so nothing is sent twice."
            finish 1
            ;;
    esac
}

# The beacon row in the shape validator_list.sh --json prints.
write_row_file() {
    python3 -c '
import json, sys
json.dump({"beacon_query_status": "ok", "beacon_url": sys.argv[2], "validators": [json.loads(sys.argv[1])]},
          open(sys.argv[3], "w"))
' "$ROW" "$BEACON" "${1:-$WORK_DIR/row.json}"
}

upgrade_main() {
    ORIG_ARGS=("$@")
    WAIT_MINUTES=60
    while [[ $# -gt 0 ]]; do
        if parse_signer_flag "$@"; then
            shift "$SIGNER_FLAG_ARGS"
            continue
        fi
        case "$1" in
            --yes) SUBMIT_YES=true; shift; continue ;;
            --help|-h) upgrade_usage; exit 0 ;;
            --validator-index|--withdrawal-address|--changes-dir|--to|--beacon-url|--el-rpc)
                [[ $# -ge 2 && -n "$2" ]] || { log_error "Missing value for $1"; exit 1; }
                ;;
            *) log_error "Unknown option: $1"; upgrade_usage >&2; exit 1 ;;
        esac
        case "$1" in
            --validator-index) VALIDATOR_INDEX="$2" ;;
            --withdrawal-address) WITHDRAWAL_ADDRESS="$2" ;;
            --changes-dir) CHANGES_DIR="$2" ;;
            --to) TARGET_TYPE="$2" ;;
            --beacon-url) export BEACON_URL="$2" ;;
            --el-rpc) EL_RPC="$2" ;;
        esac
        shift 2
    done
    check_signer_flags

    [[ "$VALIDATOR_INDEX" =~ ^[0-9]+$ ]] || { log_error "--validator-index <N> is required."; exit 1; }
    [[ "$TARGET_TYPE" == "0x01" || "$TARGET_TYPE" == "0x02" ]] || { log_error "--to takes 0x01 or 0x02."; exit 1; }
    [[ -z "$WITHDRAWAL_ADDRESS" || "$WITHDRAWAL_ADDRESS" =~ ^0x[0-9a-fA-F]{40}$ ]] ||
        { log_error "--withdrawal-address is not an address: $WITHDRAWAL_ADDRESS"; exit 1; }
    [[ -z "$CHANGES_DIR" || -d "$CHANGES_DIR" ]] || { log_error "--changes-dir not found: $CHANGES_DIR"; exit 1; }

    BEACON=$(detect_beacon_url)
    if ! read_chain; then
        log_error "Could not read validator $VALIDATOR_INDEX from the beacon node at ${BEACON} (set --beacon-url)."
        exit 1
    fi

    WORK_DIR=$(mktemp -d /tmp/vup_XXXXXX)
    # cmd_consolidate sets its own EXIT trap, which runs this too.
    CALLER_CLEANUP="rm -rf '$WORK_DIR'"
    # shellcheck disable=SC2064
    trap "$CALLER_CLEANUP" EXIT
    write_row_file

    if [[ "$V_TYPE" == "0x00" ]]; then
        step_to_0x01
    else
        check_chain_address
    fi

    if [[ "$V_TYPE" == "0x01" && "$TARGET_TYPE" == "0x02" ]]; then
        step_to_0x02
        read_chain || { log_error "Could not re-read the validator."; exit 1; }
        [[ "$V_TYPE" == "0x02" ]] || finish 3
    fi
    finish 0
}

upgrade_main "$@"
