#!/bin/bash
# Regression tests for fee-recipient handling:
# 1. exports.sh has no built-in default; env and user_config still supply it
# 2. shared validator/helper prompts, saves, or fails with the exact line
# 3. client scripts require it; Lighthouse passes --suggested-fee-recipient
# 4. doctor.sh reports missing/zero/malformed fee recipient as a failure

# Single-quoted $ here is meant for the inner bash -c or a literal grep.
# shellcheck disable=SC2016
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
export LOG_PREFIX="CI"
# shellcheck source=lib/test_utils.sh
source "$SCRIPT_DIR/lib/test_utils.sh"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/fee-recipient-test.XXXXXX")"
cleanup() { rm -rf "$TMP_ROOT"; }
trap cleanup EXIT

VALID_FEE="0x1234567890abcdef1234567890abcdef12345678"
ZERO_FEE="0x0000000000000000000000000000000000000000"

# "! cmd" does not trip errexit, so negative checks go through this.
refute() {
    if "$@"; then
        return 1
    fi
}

make_temp_repo() {
    local dest="$1"
    mkdir -p "$dest/lib" "$dest/config" "$dest/install/utils"
    cp "$PROJECT_ROOT/lib/common_functions.sh" "$dest/lib/common_functions.sh"
    cp "$PROJECT_ROOT/install/utils/configure.sh" "$dest/install/utils/configure.sh"
    cp "$PROJECT_ROOT/install/utils/doctor.sh" "$dest/install/utils/doctor.sh"
}

test_exports_has_no_default() {
    local t out
    t="$TMP_ROOT/exports-no-default"
    mkdir -p "$t"
    cp "$PROJECT_ROOT/exports.sh" "$t/exports.sh"
    out="$(env -u FEE_RECIPIENT bash -c 'source "$1/exports.sh"; printf "%s" "${FEE_RECIPIENT-UNSET}"' _ "$t")"
    [[ "$out" == "" ]]

    out="$(env FEE_RECIPIENT="$VALID_FEE" bash -c 'source "$1/exports.sh"; printf "%s" "$FEE_RECIPIENT"' _ "$t")"
    [[ "$out" == "$VALID_FEE" ]]

    mkdir -p "$t/config"
    printf "export FEE_RECIPIENT='%s'\n" "$VALID_FEE" > "$t/config/user_config.env"
    out="$(env FEE_RECIPIENT="0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" bash -c 'source "$1/exports.sh"; printf "%s" "$FEE_RECIPIENT"' _ "$t")"
    [[ "$out" == "$VALID_FEE" ]]
}

test_example_is_commented_and_empty() {
    local example="$PROJECT_ROOT/config/user_config.env.example"
    if grep -Eq '^[[:space:]]*export FEE_RECIPIENT=.*[0-9a-fA-F]{40}' "$example"; then
        return 1
    fi
    grep -Eq "^# export FEE_RECIPIENT=''.*REQUIRED" "$example"
}

test_validator() {
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/lib/common_functions.sh"
    is_valid_fee_recipient "$VALID_FEE"
    is_valid_fee_recipient "0xABCDEF0123456789abcdef0123456789ABCDEF01"
    refute is_valid_fee_recipient ""
    refute is_valid_fee_recipient "$ZERO_FEE"
    refute is_valid_fee_recipient "0x0"
    refute is_valid_fee_recipient "1234567890abcdef1234567890abcdef12345678"
    refute is_valid_fee_recipient "0x1234567890abcdef1234567890abcdef1234567g"
    refute is_valid_fee_recipient "0x1234567890abcdef1234567890abcdef123456789"
}

test_helper_accepts_valid_env() {
    local out
    out="$(env FEE_RECIPIENT="$VALID_FEE" bash -c 'source "$1/lib/common_functions.sh"; require_fee_recipient; printf "%s" "$FEE_RECIPIENT"' _ "$PROJECT_ROOT")"
    [[ "$out" == "$VALID_FEE" ]]
}

test_helper_no_terminal_fails_with_line() {
    local t out rc
    t="$TMP_ROOT/helper-notty"
    mkdir -p "$t/lib" "$t/config"
    cp "$PROJECT_ROOT/lib/common_functions.sh" "$t/lib/common_functions.sh"
    set +e
    out="$(cd "$t" && env -u FEE_RECIPIENT setsid bash -c 'source "$1/lib/common_functions.sh"; require_fee_recipient' _ "$t" </dev/null 2>&1)"
    rc=$?
    set -e
    [[ $rc -ne 0 ]]
    grep -Fq "export FEE_RECIPIENT='0x" <<< "$out"
    grep -Fq "$t/config/user_config.env" <<< "$out"
    [[ ! -f "$t/config/user_config.env" ]]
}

test_helper_prompts_until_valid_and_saves() {
    local t out
    t="$TMP_ROOT/helper-prompt"
    mkdir -p "$t/lib" "$t/config"
    cp "$PROJECT_ROOT/lib/common_functions.sh" "$t/lib/common_functions.sh"
    printf "export GRAFITTI='keep-me'\nexport FEE_RECIPIENT='%s'\n" "$ZERO_FEE" > "$t/config/user_config.env"

    out="$(python3 - "$t" "$VALID_FEE" <<'PY'
import os, pty, select, subprocess, sys, time
root, valid = sys.argv[1], sys.argv[2]
cmd = ["bash", "-c", 'source "$1/lib/common_functions.sh"; require_fee_recipient; printf "DONE:%s\\n" "$FEE_RECIPIENT"', "_", root]
master, slave = pty.openpty()
p = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, close_fds=True)
os.close(slave)
os.write(master, ("bad\n0x0000000000000000000000000000000000000000\n" + valid + "\n").encode())
data = b""
deadline = time.time() + 10
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        data += chunk
    if p.poll() is not None and not r:
        break
rc = p.wait(timeout=5)
os.close(master)
sys.stdout.write(data.decode(errors="replace"))
sys.exit(rc)
PY
)"
    grep -Fq "DONE:$VALID_FEE" <<< "$out"
    grep -Fq "Invalid fee recipient" <<< "$out"
    grep -Fq "export GRAFITTI='keep-me'" "$t/config/user_config.env"
    [[ "$(grep -c '^export FEE_RECIPIENT=' "$t/config/user_config.env")" -eq 1 ]]
    grep -Fq "export FEE_RECIPIENT='$VALID_FEE'" "$t/config/user_config.env"
    [[ "$(grep -c '^export FEE_RECIPIENT=' "$t/config/user_config.env")" -eq 1 ]]
}

test_scripts_require_fee_recipient() {
    local f
    for f in \
        install/consensus/prysm.sh \
        install/consensus/lodestar.sh \
        install/consensus/teku.sh \
        install/consensus/nimbus.sh \
        install/consensus/grandine.sh \
        install/consensus/lighthouse.sh \
        install/execution/nethermind.sh \
        install/mev/install_ethgas.sh \
        run_2.sh; do
        grep -Eq '^[[:space:]]*require_fee_recipient([[:space:]]*\|\|[[:space:]]*exit 1)?[[:space:]]*$' "$PROJECT_ROOT/$f" || {
            echo "missing require_fee_recipient in $f"
            return 1
        }
    done
    grep -q 'require_fee_recipient' "$PROJECT_ROOT/install/utils/configure.sh"
    grep -q 'is_valid_fee_recipient' "$PROJECT_ROOT/install/utils/doctor.sh"
}

test_lighthouse_passes_fee_recipient() {
    local f="$PROJECT_ROOT/install/consensus/lighthouse.sh"
    grep -Fq 'BEACON_EXEC_START=' "$f"
    grep -E '^BEACON_EXEC_START=.*--suggested-fee-recipient \$FEE_RECIPIENT' "$f"
    grep -E '^VALIDATOR_EXEC_START=.*--suggested-fee-recipient \$FEE_RECIPIENT' "$f"
}

test_helper_end_of_input_stops() {
    local t rc
    t="$TMP_ROOT/helper-eof"
    mkdir -p "$t/lib" "$t/config"
    cp "$PROJECT_ROOT/lib/common_functions.sh" "$t/lib/common_functions.sh"
    rc=0
    timeout 20 python3 - "$t" >/dev/null <<'PY' || rc=$?
import os, pty, sys
root = sys.argv[1]
os.environ.pop("FEE_RECIPIENT", None)
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", 'source "$1/lib/common_functions.sh"; require_fee_recipient', "_", root])
os.write(fd, b"\x04")
try:
    while os.read(fd, 4096):
        pass
except OSError:
    pass
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
    [[ $rc -eq 1 ]]
    [[ ! -f "$t/config/user_config.env" ]]
}

# Run "$@" on a fresh terminal, typing $INPUT, and return its exit status.
on_tty() {
    timeout 20 python3 - "$@" <<'PY'
import os, pty, sys
os.environ.pop("FEE_RECIPIENT", None)
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
os.write(fd, os.environ.get("INPUT", "").encode())
try:
    while True:
        chunk = os.read(fd, 4096)
        if not chunk:
            break
        sys.stdout.write(chunk.decode(errors="replace"))
except OSError:
    pass
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
}

test_unattended_never_prompts() {
    local t out rc
    t="$TMP_ROOT/unattended-tty"
    make_temp_repo "$t"
    rc=0
    out="$(ETH2_NON_INTERACTIVE=1 on_tty bash -c 'source "$1/lib/common_functions.sh"; require_fee_recipient' _ "$t")" || rc=$?
    [[ $rc -eq 1 ]]
    refute grep -Fq "Enter your ETH fee recipient" <<< "$out"
    # configure.sh --non-interactive on a terminal, without the variable set.
    out="$(HOME="$t" on_tty env -u ETH2_NON_INTERACTIVE bash "$t/install/utils/configure.sh" --non-interactive)"
    grep -Fq "Phase 2 will stop until" <<< "$out"
    refute grep -Fq "Enter your ETH fee recipient" <<< "$out"
}

test_save_failure_is_reported() {
    local t out rc
    t="$TMP_ROOT/save-fails"
    mkdir -p "$t/lib"
    cp "$PROJECT_ROOT/lib/common_functions.sh" "$t/lib/common_functions.sh"
    : > "$t/config" # a file where the config directory belongs
    rc=0
    out="$(INPUT="$VALID_FEE"$'\n' on_tty bash -c 'source "$1/lib/common_functions.sh"; require_fee_recipient' _ "$t")" || rc=$?
    [[ $rc -eq 1 ]]
    grep -Fq "Could not save FEE_RECIPIENT" <<< "$out"
}

test_save_keeps_file_mode() {
    local t
    t="$TMP_ROOT/helper-mode"
    mkdir -p "$t/lib"
    cp "$PROJECT_ROOT/lib/common_functions.sh" "$t/lib/common_functions.sh"
    bash -c 'source "$1/lib/common_functions.sh"; _save_fee_recipient "$2"' _ "$t" "$VALID_FEE"
    [[ "$(stat -c %a "$t/config/user_config.env")" == "644" ]]
    chmod 600 "$t/config/user_config.env"
    bash -c 'source "$1/lib/common_functions.sh"; _save_fee_recipient "$2"' _ "$t" "$VALID_FEE"
    [[ "$(stat -c %a "$t/config/user_config.env")" == "600" ]]
}

test_configure_rerun_keeps_saved_address() {
    local t
    t="$TMP_ROOT/configure-rerun"
    make_temp_repo "$t"
    printf "export FEE_RECIPIENT='%s'\n" "$VALID_FEE" > "$t/config/user_config.env"
    (cd "$t" && env -u FEE_RECIPIENT HOME="$t" setsid bash "$t/install/utils/configure.sh" --non-interactive </dev/null >/dev/null 2>&1)
    grep -Fxq "export FEE_RECIPIENT='$VALID_FEE'" "$t/config/user_config.env"
}

test_configure_no_terminal_finishes_without_line() {
    local t out
    t="$TMP_ROOT/configure-notty"
    make_temp_repo "$t"
    out="$(cd "$t" && env -u FEE_RECIPIENT ETH2_NON_INTERACTIVE=1 HOME="$t" setsid bash "$t/install/utils/configure.sh" --non-interactive </dev/null 2>&1)"
    [[ -f "$t/config/user_config.env" ]]
    grep -Fq "Phase 2 will stop until" <<< "$out"
    refute grep -Eq "^export FEE_RECIPIENT=['\"]?0x0{40}" "$t/config/user_config.env"
    refute grep -Fq "0xa1feaF41d843d53d0F6bEd86a8cF592cE21C409e" "$t/config/user_config.env"
    grep -Fq "export EXEC_CLIENT=" "$t/config/user_config.env"
    # Wizard never offers holesky and never prefills a fee value.
    refute grep -q '"holesky"' "$PROJECT_ROOT/install/utils/configure.sh"
    refute grep -q '0x0000000000000000000000000000000000000000' "$PROJECT_ROOT/install/utils/configure.sh"
}

test_configure_prompts_and_saves_on_tty() {
    local t out
    t="$TMP_ROOT/configure-tty"
    make_temp_repo "$t"
    mkdir -p "$t/bin"
    cat > "$t/bin/whiptail" <<'WHIP'
#!/bin/bash
args=("$@"); mode=""; title=""
for ((i=0; i<${#args[@]}; i++)); do
  case "${args[$i]}" in
    --title) title="${args[$((i+1))]}" ;;
    --msgbox|--yesno|--inputbox|--menu) mode="${args[$i]}" ;;
  esac
done
case "$mode" in
  --msgbox) exit 0 ;;
  --yesno)
    if [[ "${args[*]}" == *"Phase 1"* ]]; then exit 1; fi
    exit 0 ;;
  --inputbox) printf 'Eth2QuickStart\n' >&2; exit 0 ;;
  --menu)
    case "$title" in
      "Network Selection") printf 'mainnet\n' >&2 ;;
      "Hardware Profile") printf 'high\n' >&2 ;;
      "MEV Configuration") printf 'mev-boost\n' >&2 ;;
      *) printf 'geth\n' >&2 ;;
    esac
    exit 0 ;;
esac
exit 0
WHIP
    chmod +x "$t/bin/whiptail"
    out="$(python3 - "$t" "$VALID_FEE" <<'PYINNER'
import os, pty, select, sys, time
root, valid = sys.argv[1], sys.argv[2]
cmd = ["bash", root + "/install/utils/configure.sh", "--interactive"]
env = dict(os.environ)
env.pop("FEE_RECIPIENT", None)
env["TERM"] = "xterm"
env["PATH"] = root + "/bin:" + env.get("PATH", "")
pid, fd = pty.fork()
if pid == 0:
    os.execvpe(cmd[0], cmd, env)
time.sleep(0.5)
os.write(fd, ("bad\n" + valid + "\n").encode())
data = b""
status = None
deadline = time.time() + 20
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 0.2)
    if r:
        try:
            chunk = os.read(fd, 4096)
        except OSError:
            break
        if not chunk:
            break
        data += chunk
    elif status is None:
        done, wait_status = os.waitpid(pid, os.WNOHANG)
        if done:
            status = wait_status
    else:
        break
if status is None:
    _, status = os.waitpid(pid, 0)
os.close(fd)
sys.stdout.write(data.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(status))
PYINNER
)"
    [[ -f "$t/config/user_config.env" ]]
    grep -Fq "export FEE_RECIPIENT='$VALID_FEE'" "$t/config/user_config.env"
    grep -Fq "Invalid fee recipient" <<< "$out"
}

test_doctor_reports_fee_failures() {
    local t status
    for status in missing zero malformed valid; do
        t="$TMP_ROOT/doctor-$status"
        mkdir -p "$t/install/utils" "$t/lib" "$t/config" "$t/bin"
        cp "$PROJECT_ROOT/install/utils/doctor.sh" "$t/install/utils/doctor.sh"
        chmod +x "$t/install/utils/doctor.sh"
        case "$status" in
            missing) printf '#!/bin/bash\n' > "$t/exports.sh" ;;
            zero) printf '#!/bin/bash\nexport FEE_RECIPIENT="%s"\n' "$ZERO_FEE" > "$t/exports.sh" ;;
            malformed) printf '#!/bin/bash\nexport FEE_RECIPIENT="0x1234"\n' > "$t/exports.sh" ;;
            valid) printf '#!/bin/bash\nexport FEE_RECIPIENT="%s"\n' "$VALID_FEE" > "$t/exports.sh" ;;
        esac
        cat > "$t/lib/common_functions.sh" <<'STUB'
#!/bin/bash
RED=''; GREEN=''; YELLOW=''; BLUE=''; NC=''
check_service_status() { printf '%s\n' "disabled"; }
check_port() { return 1; }
log_info() { :; }
log_warn() { :; }
log_error() { :; }
STUB
        sed -n '/^json_escape() {$/,/^}$/p' "$PROJECT_ROOT/lib/common_functions.sh" >> "$t/lib/common_functions.sh"
        sed -n '/^is_valid_fee_recipient() {$/,/^}$/p' "$PROJECT_ROOT/lib/common_functions.sh" >> "$t/lib/common_functions.sh"
        for cmd in systemctl ps curl host nslookup ufw; do
            printf '#!/bin/bash\nexit 0\n' > "$t/bin/$cmd"
            chmod +x "$t/bin/$cmd"
        done
        local output
        output="$(PATH="$t/bin:$PATH" "$t/install/utils/doctor.sh" --json 2>/dev/null || true)"
        if [[ "$status" == "valid" ]]; then
            jq -e '.checks[] | select(.name | startswith("Fee recipient configured")) | .status == "pass"' >/dev/null <<< "$output"
        else
            jq -e '.checks[] | select(.name | startswith("Fee recipient missing")) | .status == "fail"' >/dev/null <<< "$output"
        fi
    done
}

run_check() {
    local name="$1" fn="$2" rc
    # Not inside "if": that would switch errexit off and only the last line would count.
    set +e
    (set -e; "$fn")
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then
        record_test "$name" "PASS"
    else
        record_test "$name" "FAIL"
    fi
}

run_check "exports.sh has no default; env and user_config supply it" test_exports_has_no_default
run_check "example file has commented empty required fee line" test_example_is_commented_and_empty
run_check "fee recipient validator accepts/rejects correctly" test_validator
run_check "helper accepts valid env value" test_helper_accepts_valid_env
run_check "helper fails with exact line when no terminal" test_helper_no_terminal_fails_with_line
run_check "helper prompts until valid and saves to user_config.env" test_helper_prompts_until_valid_and_saves
run_check "client scripts and run_2 require fee recipient" test_scripts_require_fee_recipient
run_check "lighthouse passes --suggested-fee-recipient to bn and vc" test_lighthouse_passes_fee_recipient
run_check "prompt stops at end of input" test_helper_end_of_input_stops
run_check "saving keeps the config file mode" test_save_keeps_file_mode
run_check "non-interactive rerun keeps the saved address" test_configure_rerun_keeps_saved_address
run_check "non-interactive configure finishes without fee line and omits holesky" test_configure_no_terminal_finishes_without_line
run_check "interactive configure prompts and saves fee recipient" test_configure_prompts_and_saves_on_tty
run_check "unattended runs never prompt" test_unattended_never_prompts
run_check "a failed save is reported" test_save_failure_is_reported
run_check "doctor reports missing/zero/malformed fee as failure" test_doctor_reports_fee_failures

print_test_summary
