#!/bin/bash

# Shared implementation for the 0x01 / 0x02 validator creation helpers.
# Expects the caller to set SCRIPT_DIR, ROOT_DIR, CRED_TYPE and CRED_KIND
# before sourcing this file.

LAUNCH=false
TOOL="auto"
MODE="new-mnemonic"
CHAIN="mainnet"
FOLDER="$ROOT_DIR/validator_keys"
NUM_VALIDATORS=1
MNEMONIC_LANGUAGE="English"
EXECUTION_ADDRESS=""

usage() {
    cat <<EOF
Usage: ./install/utils/validator_create_${CRED_TYPE}.sh [options]

Options:
  --launch                    Launch the detected deposit CLI interactively.
  --tool <auto|deposit|deposit-sh>
                              Select the deposit tool launcher.
  --mode <new-mnemonic|existing-mnemonic>
                              Select the deposit CLI subcommand.
  --chain <name>              Chain name passed to the deposit CLI (default: mainnet).
  --folder <path>             Output folder for keystores and deposit data.
  --num-validators <n>        Number of validators to create (default: 1).
  --mnemonic-language <lang>   Mnemonic language passed to the deposit CLI.
  --execution-address <addr>   Withdrawal address / execution address.
  --help                      Show this help.

This helper prints the offline key-generation checklist and, when launched,
starts the official deposit CLI with the flag for ${CRED_TYPE} / ${CRED_KIND}
withdrawal credentials.
EOF
}

show_entry_checklist() {
    cat <<EOF

=== ${CRED_TYPE} Validator Entry Checklist ===

- Use an offline or otherwise isolated machine for key generation.
- Generate a new mnemonic unless you intentionally want to derive from a
  secure existing mnemonic.
- Use a withdrawal address you control and can recover.
- Choose ${CRED_KIND} / ${CRED_TYPE} withdrawal credentials in the deposit tool.
- Save the keystore passwords, mnemonic backup, and deposit_data file securely.
- Verify the deposit contract address before sending ETH.
- After deposit, import the keystores into the validator client on the node.

EOF
}

show_local_inventory() {
    if [[ ! -x "$SCRIPT_DIR/validator_list.sh" ]]; then
        return 0
    fi

    log_info "Current local validator inventory:"
    "$SCRIPT_DIR/validator_list.sh" || true
}

# The flag that makes the CLI create 0x01 instead of its default. ethstaker 1.4.0
# defaults to compounding (0x02) and documents --regular_withdrawal; 1.3.0 only
# knows --regular-withdrawal, which 1.4.0 accepts but still asks the compounding
# question. Prints nothing for a CLI that cannot create 0x02 at all.
regular_withdrawal_flag() {
    local launcher="$1" help_text
    help_text="$("$launcher" --language english "$MODE" --help </dev/null 2>/dev/null || true)"
    if [[ "$help_text" == *--regular_withdrawal* ]]; then
        printf '%s\n' "--regular_withdrawal"
    elif [[ "$help_text" == *--regular-withdrawal* ]]; then
        printf '%s\n' "--regular-withdrawal"
    elif [[ -z "$help_text" || "$help_text" == *--compounding* ]]; then
        # Unknown options: guessing could leave 1.4.0 on its 0x02 default.
        return 1
    fi
}

print_command_preview() {
    local launcher="deposit.sh"
    local launcher_detected
    if launcher_detected=$(find_deposit_launcher 2>/dev/null); then
        launcher="$launcher_detected"
    fi
    local cmd=("$launcher" "$MODE")
    if [[ "$CRED_TYPE" == "0x02" ]]; then
        cmd+=("--compounding")
    else
        local regular_flag="--regular_withdrawal"
        if [[ -n "${launcher_detected:-}" ]]; then
            regular_flag="$(regular_withdrawal_flag "$launcher_detected")" || regular_flag="--regular_withdrawal"
        fi
        [[ -z "$regular_flag" ]] || cmd+=("$regular_flag")
    fi
    cmd+=("--num_validators=$NUM_VALIDATORS")
    cmd+=("--mnemonic_language=$MNEMONIC_LANGUAGE")
    cmd+=("--chain=$CHAIN")
    cmd+=("--folder=$FOLDER")
    if [[ -n "$EXECUTION_ADDRESS" ]]; then
        cmd+=("--execution_address=$EXECUTION_ADDRESS")
    fi

    printf "\n"
    printf "Recommended command template:\n\n"
    local IFS=' '
    printf "  %s\n\n" "${cmd[*]}"
    printf "If your installed deposit CLI asks for withdrawal credential type, select\n"
    printf "the %s / %s option.\n\n" "$CRED_KIND" "$CRED_TYPE"
}

find_deposit_launcher() {
    case "$TOOL" in
        deposit)
            if command -v deposit >/dev/null 2>&1; then
                printf '%s\n' "deposit"
                return 0
            fi
            ;;
        deposit-sh)
            if command -v deposit.sh >/dev/null 2>&1; then
                printf '%s\n' "deposit.sh"
                return 0
            fi
            ;;
        auto)
            if command -v deposit >/dev/null 2>&1; then
                printf '%s\n' "deposit"
                return 0
            fi
            if command -v deposit.sh >/dev/null 2>&1; then
                printf '%s\n' "deposit.sh"
                return 0
            fi
            ;;
        *)
            log_error "Unknown tool selection: $TOOL"
            return 1
            ;;
    esac

    return 1
}

launch_deposit_tool() {
    local launcher
    launcher=$(find_deposit_launcher) || return 1

    # The deposit CLI writes encrypted validator keystores and other key
    # material into FOLDER. Run the CLI under umask 077 so a default umask
    # (022) cannot leave those files (or a newly created folder) world-readable,
    # and tighten an existing folder before writing into it.
    local folder_check="$FOLDER"
    # A trailing "/" or "/." makes -L follow the link, so strip both first.
    while [[ "$folder_check" == */ || "$folder_check" == */. ]] && [[ "$folder_check" != "/" ]]; do
        if [[ "$folder_check" == */. ]]; then
            folder_check="${folder_check%.}"
        else
            folder_check="${folder_check%/}"
        fi
    done
    if [[ -L "$folder_check" ]]; then
        log_error "Refusing to write validator keys through a symlinked folder: $FOLDER"
        return 1
    fi
    if [[ -e "$folder_check" && ! -d "$folder_check" ]]; then
        log_error "Validator key output path is not a directory: $FOLDER"
        return 1
    fi
    if [[ -d "$folder_check" ]] && ! chmod 700 "$folder_check"; then
        log_error "Failed to restrict permissions on output folder: $FOLDER"
        return 1
    fi

    local args=()
    args+=("$MODE")
    if [[ "$CRED_TYPE" == "0x02" ]]; then
        args+=("--compounding")
    else
        local regular_flag
        if ! regular_flag="$(regular_withdrawal_flag "$launcher")"; then
            log_error "Could not find the 0x01 option in '$launcher $MODE --help'; no keys were created."
            log_error "Deposit CLI 1.4.0 creates 0x02 validators unless told otherwise."
            return 1
        fi
        [[ -z "$regular_flag" ]] || args+=("$regular_flag")
    fi
    args+=("--num_validators=$NUM_VALIDATORS")
    args+=("--mnemonic_language=$MNEMONIC_LANGUAGE")
    args+=("--chain=$CHAIN")
    args+=("--folder=$FOLDER")
    if [[ -n "$EXECUTION_ADDRESS" ]]; then
        args+=("--execution_address=$EXECUTION_ADDRESS")
    fi

    log_info "Launching local deposit CLI: $launcher $MODE"
    ( umask 077; exec "$launcher" "${args[@]}" )
}

main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --launch)
                LAUNCH=true
                ;;
            --tool)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --tool" >&2; exit 1; }
                TOOL="$1"
                ;;
            --mode)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --mode" >&2; exit 1; }
                MODE="$1"
                ;;
            --chain)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --chain" >&2; exit 1; }
                CHAIN="$1"
                ;;
            --folder)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --folder" >&2; exit 1; }
                FOLDER="$1"
                ;;
            --num-validators|--num_validators)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --num-validators" >&2; exit 1; }
                NUM_VALIDATORS="$1"
                ;;
            --mnemonic-language|--mnemonic_language)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --mnemonic-language" >&2; exit 1; }
                MNEMONIC_LANGUAGE="$1"
                ;;
            --execution-address|--execution_address|--eth1_withdrawal_address|--eth1-withdrawal-address)
                shift
                [[ $# -gt 0 ]] || { echo "Missing value for --execution-address" >&2; exit 1; }
                EXECUTION_ADDRESS="$1"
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

    show_entry_checklist
    show_local_inventory
    print_command_preview

    if [[ "$LAUNCH" != "true" ]]; then
        log_info "Run again with --launch to open the deposit CLI directly."
        exit 0
    fi

    if ! launch_deposit_tool; then
        log_error "No supported local deposit CLI was found."
        log_info "Install ethstaker-deposit-cli, then re-run this helper with --launch."
        exit 1
    fi
}
