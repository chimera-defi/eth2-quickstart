#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

# Run the installer with a stub crontab that records what would be installed.
install_with_schedule() {
    local work="$1" schedule="$2"
    mkdir -p "$work/bin"
    cat > "$work/bin/crontab" <<'SH'
#!/bin/sh
[ "$1" = "-l" ] && exit 0
cp "$1" "${CRONTAB_OUT:?}"
SH
    chmod +x "$work/bin/crontab"
    CRONTAB_OUT="$work/installed" PATH="$work/bin:$PATH" \
        bash "$PROJECT_ROOT/scripts/install-cli-anything-pr-watch-cron.sh" \
        --state-dir "$work/state" --schedule "$schedule"
}

test_five_field_schedule_is_installed() {
    local work
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    install_with_schedule "$work" "*/5 1-3 * * 1,2" >/dev/null
    grep -Fq "*/5 1-3 * * 1,2 '" "$work/installed"
}

test_wrong_field_count_is_rejected() {
    local work schedule rc
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    for schedule in "0 0 * * * reboot" "0 0 * *"; do
        rc=0
        install_with_schedule "$work" "$schedule" >"$work/out" 2>&1 || rc=$?
        [[ "$rc" -eq 2 ]]
        grep -Fq "five cron fields" "$work/out"
        [[ ! -e "$work/installed" ]]
    done
}

test_other_whitespace_is_rejected() {
    local work schedule rc
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    for schedule in $'0 0 * * *\vreboot' $'0 0 * * *\freboot' $'0 0 * * *\nreboot' $'0 0 * * *\rreboot'; do
        rc=0
        install_with_schedule "$work" "$schedule" >"$work/out" 2>&1 || rc=$?
        [[ "$rc" -eq 2 ]]
        grep -Fq "unsupported characters" "$work/out"
        [[ ! -e "$work/installed" ]]
    done
}

test_tab_separated_schedule_is_installed() {
    local work
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    install_with_schedule "$work" $'0\t0\t*\t*\t*' >/dev/null
    grep -Fq $'0\t0\t*\t*\t* ' "$work/installed"
}

run_test "five-field schedule is installed" test_five_field_schedule_is_installed
run_test "schedule with a wrong field count is rejected" test_wrong_field_count_is_rejected
run_test "vertical tab, form feed and line breaks are rejected" test_other_whitespace_is_rejected
run_test "tab-separated schedule is installed" test_tab_separated_schedule_is_installed

print_summary
