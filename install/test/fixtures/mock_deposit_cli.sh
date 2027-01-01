#!/bin/bash
# Stand-in for ethstaker-deposit-cli 1.4.0. It behaves the way the real one does
# where the helper depends on it; test_withdrawal_sign_real_cli.sh checks the
# same flows against the real binary.
set -Eeuo pipefail

if [[ "${1:-}" == "--version" ]]; then
    echo "deposit, version ${MOCK_VERSION:-1.4.0}"
    exit 0
fi
[[ -z "${MOCK_DEPOSIT_LOG:-}" ]] || echo "[MOCK] deposit.sh $*" >> "$MOCK_DEPOSIT_LOG"

if [[ "${1:-} ${2:-}" != "--language english" ]]; then
    # Without --language the real CLI asks for one, takes whatever it is given
    # as the answer and prints it back.
    printf 'Please choose your language: '
    IFS= read -r answer
    printf "'%s' is not a valid language option\n" "$answer"
    exit 1
fi

out_dir="" indices="" address="" start=""
for arg in "$@"; do
    case "$arg" in
        --language|english|--ignore_connectivity|generate-bls-to-execution-change) ;;
        --bls_to_execution_changes_folder=*) out_dir="${arg#*=}" ;;
        --validator_indices=*) indices="${arg#*=}" ;;
        --withdrawal_address=*) address="${arg#*=}" ;;
        --validator_start_index=*) start="${arg#*=}" ;;
        --chain=*|--bls_withdrawal_credentials_list=*) ;;
        *) echo "Error: No such option '${arg%%=*}'."; exit 2 ;;
    esac
done
if [[ -z "$start" ]]; then
    printf 'Please enter the index position for the keys: '
    IFS= read -r start
fi

case "${MOCK_MODE:-}" in
    unknown-prompt) printf 'Please choose something new: '; IFS= read -r answer; echo "got '$answer'"; exit 1 ;;
    yes-no) printf 'Continue? [y/N]: '; IFS= read -r answer; exit 1 ;;
esac

printf '\nRepeat your withdrawal address for confirmation.: '
IFS= read -r repeated
[[ "$repeated" == "$address" ]] || { echo "Error: the two entered values do not match."; exit 1; }

printf 'Please enter your mnemonic separated by spaces (" "). Note: you only need to enter the first 4 letters of each word.: '
IFS= read -r mnemonic
[[ -z "${MOCK_MNEMONIC_LOG:-}" ]] || printf '%s\n' "$mnemonic" >> "$MOCK_MNEMONIC_LOG"

case "${MOCK_MODE:-}" in
    reprompt)
        printf '\nError: That is not a valid mnemonic, please check for typos.\n'
        printf 'Please enter your mnemonic separated by spaces (" ").: '
        IFS= read -r _ ; exit 1 ;;
    echo-and-fail)
        printf '\nYou typed: %s\nError: could not use %s\n' "$mnemonic" "$mnemonic"
        exit 1 ;;
    mismatch)
        printf '\nethstaker_deposit.exceptions.ValidationError: The given withdrawal credentials does not match the old BLS withdrawal credentials that mnemonic generated.\n'
        exit 1 ;;
    slow-progress)
        printf '\rCreating your keys:  [------------]  0/1'
        sleep 4
        printf '\rCreating your keys:  [############]  1/1\n' ;;
    hang)
        printf '\nWorking on %s\n' "$mnemonic"
        echo "$$" > "$MOCK_MARKER"
        sleep 60 ;;
esac

mkdir -p "$out_dir/bls_to_execution_changes"
python3 - "$out_dir/bls_to_execution_changes" "$indices" "$address" "${MOCK_MODE:-}" <<'PYEOF'
import json, os, sys
out_dir, indices, address, mode = sys.argv[1:5]
idxs = [i for i in indices.split(',') if i]
if mode == 'partial':
    idxs = idxs[:1]
# ONE timestamped file for ALL validators. Fixed epoch keeps assertions stable.
records = [{'message': {'to_execution_address': address.lower(), 'validator_index': idx},
            'signature': '0xdeadbeef'} for idx in idxs]
with open(os.path.join(out_dir, 'bls_to_execution_change-1700000000.json'), 'w') as fh:
    json.dump(records, fh)
    fh.write('\n')
PYEOF
[[ "${TERM:-}" == dumb ]] || { echo "Error: terminal type ${TERM:-unset}"; exit 1; }
printf '\nSuccess!\n\nPress any key.'
IFS= read -r -n 1 _ || true
case "${MOCK_MODE:-}" in
    unknown-after-pause)
        printf '\nPlease choose something new: '
        IFS= read -r _ || true
        exit 1 ;;
esac
