#!/bin/bash
# Test suite for common_functions.sh
# Tests the 4 new functions added to prevent runtime issues
#
# Safety: This test uses mock functions to prevent actual system modifications.
# Run with USE_MOCKS=true (default) for safe testing.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

# Source exports and common functions
source "$PROJECT_ROOT/exports.sh"
source "$PROJECT_ROOT/lib/common_functions.sh"

# Apply mocks for safe testing (prevents actual systemctl, apt, etc. calls)
USE_MOCKS="${USE_MOCKS:-true}"
MOCK_FILE="$PROJECT_ROOT/test/lib/mock_functions.sh"

if [[ "$USE_MOCKS" == "true" ]] && [[ -f "$MOCK_FILE" ]]; then
    echo "[INFO] Applying mock functions for safe testing..."
    # shellcheck source=../../test/lib/mock_functions.sh
    source "$MOCK_FILE"
    apply_mocks
    echo "[INFO] Mock functions applied - no system changes will be made"
else
    echo "[WARN] Running WITHOUT mocks - system changes may occur!"
    echo "[WARN] Set USE_MOCKS=true and ensure test/lib/mock_functions.sh exists for safe testing"
fi

# Test helper functions

# Test 1: get_latest_release with valid repo
test_get_latest_release_valid() {
    # Skip under mocks: mock_get_latest_release always returns a version, so
    # the assertion below can never fail (real coverage lives in
    # test/validate_downloads.sh, which runs with USE_MOCKS=false).
    if [[ "$USE_MOCKS" == "true" ]]; then
        echo "  Skipped (mocks always succeed - test requires real network)"
        return 0
    fi

    local version
    version=$(get_latest_release "besu-eth/besu")

    if [[ -n "$version" ]]; then
        echo "  Got version: $version"
        return 0
    else
        echo "  ERROR: No version returned"
        return 1
    fi
}

# Test 2: get_latest_release with invalid repo
test_get_latest_release_invalid() {
    # Skip this test when mocks are enabled (mocks always succeed)
    if [[ "$USE_MOCKS" == "true" ]]; then
        echo "  Skipped (mocks always succeed - test requires real network)"
        return 0
    fi
    
    # Should return 1 (failure) but not crash
    if ! get_latest_release "nonexistent/repo123456789" >/dev/null 2>&1; then
        echo "  Correctly handled invalid repo"
        return 0
    else
        echo "  ERROR: Should have failed for invalid repo"
        return 1
    fi
}

# Test 3: extract_archive with tar.gz
test_extract_archive_targz() {
    local test_dir="/tmp/test_extract_$$"
    mkdir -p "$test_dir/test_content"
    echo "test data" > "$test_dir/test_content/file.txt"
    
    # Create test archive
    (cd "$test_dir" && tar -czf test.tar.gz test_content/)
    
    # Test extraction
    local extract_dir="/tmp/test_extract_dest_$$"
    mkdir -p "$extract_dir"
    
    if extract_archive "$test_dir/test.tar.gz" "$extract_dir" 0; then
        if [[ -f "$extract_dir/test_content/file.txt" ]]; then
            echo "  Successfully extracted tar.gz"
            rm -rf "$test_dir" "$extract_dir"
            return 0
        else
            echo "  ERROR: File not found after extraction"
            rm -rf "$test_dir" "$extract_dir"
            return 1
        fi
    else
        echo "  ERROR: extract_archive failed"
        rm -rf "$test_dir" "$extract_dir"
        return 1
    fi
}

# Test 4: extract_archive with strip-components
test_extract_archive_strip() {
    local test_dir="/tmp/test_extract_strip_$$"
    mkdir -p "$test_dir/outer/inner"
    echo "test data" > "$test_dir/outer/inner/file.txt"
    
    # Create test archive
    (cd "$test_dir" && tar -czf test.tar.gz outer/)
    
    # Test extraction with strip=1
    local extract_dir="/tmp/test_extract_strip_dest_$$"
    mkdir -p "$extract_dir"
    
    if extract_archive "$test_dir/test.tar.gz" "$extract_dir" 1; then
        if [[ -f "$extract_dir/inner/file.txt" ]]; then
            echo "  Successfully stripped one component"
            rm -rf "$test_dir" "$extract_dir"
            return 0
        else
            echo "  ERROR: Strip-components didn't work correctly"
            rm -rf "$test_dir" "$extract_dir"
            return 1
        fi
    else
        echo "  ERROR: extract_archive with strip failed"
        rm -rf "$test_dir" "$extract_dir"
        return 1
    fi
}

# Test: strip-components must not let a backslash-named symlink escape
test_extract_archive_backslash_symlink_escape() {
    local test_dir="/tmp/test_extract_bslash_$$"
    local extract_dir="/tmp/test_extract_bslash_dest_$$"
    mkdir -p "$test_dir/top\\x" "$extract_dir"
    ln -s ../evil "$test_dir/top\\x/link"

    (cd "$test_dir" && tar -czf test.tar.gz 'top\x')

    if extract_archive "$test_dir/test.tar.gz" "$extract_dir" 1; then
        echo "  ERROR: extract_archive accepted an escaping symlink"
        rm -rf "$test_dir" "$extract_dir"
        return 1
    fi
    if [[ -e "$extract_dir/link" || -L "$extract_dir/link" ]]; then
        echo "  ERROR: escaping symlink was extracted"
        rm -rf "$test_dir" "$extract_dir"
        return 1
    fi
    echo "  Rejected backslash symlink escape after strip-components"
    rm -rf "$test_dir" "$extract_dir"
    return 0
}

# Test: a symlink to a link created later must not escape after extraction
test_extract_archive_rejects_forward_symlink_chain_escape() {
    local test_dir="/tmp/test_extract_fwd_$$"
    local extract_dir="/tmp/test_extract_fwd_dest_$$"
    mkdir -p "$test_dir" "$extract_dir"
    python3 - "$test_dir" <<'PY'
import sys, tarfile
SYM, HARD = tarfile.SYMTYPE, tarfile.LNKTYPE
archives = {
    "symlink": (("sub/b", SYM, "x"), ("sub/a", SYM, "b/../y"), ("sub/x", SYM, "..")),
    "hardlink": (("sub/b", SYM, "x"), ("sub/h", HARD, "sub/b"), ("sub/a", SYM, "h/../y"), ("sub/x", SYM, "..")),
}
for label, members in archives.items():
    with tarfile.open(f"{sys.argv[1]}/{label}.tar.gz", "w:gz") as tf:
        for name, kind, target in members:
            link = tarfile.TarInfo(name)
            link.type = kind
            link.linkname = target
            tf.addfile(link)
PY

    local label output
    for label in symlink hardlink; do
        if output=$(extract_archive "$test_dir/$label.tar.gz" "$extract_dir" 2>&1); then
            echo "  ERROR: extract_archive accepted a forward-referenced $label chain escape"
            rm -rf "$test_dir" "$extract_dir"
            return 1
        fi
        if [[ "$output" != *"symlink leaves archive root or never ends"* ]]; then
            echo "  ERROR: $label chain was refused for another reason: $output"
            rm -rf "$test_dir" "$extract_dir"
            return 1
        fi
    done
    echo "  Rejected forward-referenced symlink and hardlink chain escapes"
    rm -rf "$test_dir" "$extract_dir"
    return 0
}

# Test 5: validate_menu_choice with valid input
test_validate_menu_choice_valid() {
    if validate_menu_choice "3" 5; then
        echo "  Accepted valid choice (3 in range 1-5)"
        return 0
    else
        echo "  ERROR: Rejected valid choice"
        return 1
    fi
}

# Test 6: validate_menu_choice with invalid input
test_validate_menu_choice_invalid() {
    if ! validate_menu_choice "10" 5; then
        echo "  Correctly rejected out-of-range choice (10 > 5)"
        return 0
    else
        echo "  ERROR: Accepted out-of-range choice"
        return 1
    fi
}

# Test 7: validate_menu_choice with non-numeric input
test_validate_menu_choice_nonnumeric() {
    if ! validate_menu_choice "abc" 5; then
        echo "  Correctly rejected non-numeric input"
        return 0
    else
        echo "  ERROR: Accepted non-numeric input"
        return 1
    fi
}

# Test 8: stop_all_services exits cleanly
test_stop_all_services() {
    if [[ "$USE_MOCKS" == "true" ]]; then
        # Mocked systemctl is deterministic - the call must succeed
        if stop_all_services 2>/dev/null; then
            echo "  Function succeeded under mocks"
            return 0
        fi
        echo "  ERROR: stop_all_services failed under mocks"
        return 1
    fi

    # On a real host services may legitimately be absent; require a clean
    # exit (0 or 1), not a crash (e.g. unbound variable exits with 127/2)
    local rc=0
    stop_all_services 2>/dev/null || rc=$?
    if (( rc <= 1 )); then
        echo "  Function exited cleanly (rc=$rc)"
        return 0
    fi
    echo "  ERROR: stop_all_services exited with $rc"
    return 1
}

# Test 9: download_file calls secure_download
test_download_file_calls_secure() {
    # Check the source file (not the function type, which may be mocked)
    if grep -A10 "^download_file()" "$PROJECT_ROOT/lib/common_functions.sh" | grep -q "secure_download"; then
        echo "  download_file correctly calls secure_download in source"
        return 0
    else
        echo "  ERROR: download_file doesn't call secure_download"
        return 1
    fi
}

# Test 10: check_system_compatibility works without root
test_check_system_compatibility_nonroot() {
    # This should work even as non-root user
    if check_system_compatibility >/dev/null 2>&1; then
        echo "  check_system_compatibility works without root"
        return 0
    else
        echo "  ERROR: check_system_compatibility failed"
        return 1
    fi
}

# Test 11: Regression - collect uses getent for SUDO_USER home (non-/home paths)
test_getent_for_sudo_user() {
    if grep -q "getent passwd.*SUDO_USER" "$PROJECT_ROOT/lib/common_functions.sh"; then
        echo "  collect uses getent for SUDO_USER home"
        return 0
    else
        echo "  ERROR: getent for SUDO_USER missing (needed for non-/home paths)"
        return 1
    fi
}

# Test 12: Canonical service registry contains expected services
test_service_registry_contains_expected() {
    local expected=("eth1" "cl" "validator" "mev" "commit-boost-pbs" "commit-boost-signer" "ethgas" "nginx" "caddy")
    local service
    local found
    local existing

    for service in "${expected[@]}"; do
        found=false
        for existing in "${ETH_ALL_SERVICES[@]}"; do
            if [[ "$existing" == "$service" ]]; then
                found=true
                break
            fi
        done
        if [[ "$found" != "true" ]]; then
            echo "  ERROR: Missing service in ETH_ALL_SERVICES: $service"
            return 1
        fi
    done

    echo "  ETH_ALL_SERVICES contains expected service names"
    return 0
}

# Test 13: New service helper functions exist
test_service_helpers_exist() {
    local funcs=(
        "service_exists"
        "service_enabled"
        "service_active"
        "start_all_services"
        "restart_all_services"
        "show_service_status"
        "choose_mev_stack"
    )
    local fn
    for fn in "${funcs[@]}"; do
        if ! declare -f "$fn" >/dev/null 2>&1; then
            echo "  ERROR: Missing function: $fn"
            return 1
        fi
    done

    echo "  Service helper functions exist"
    return 0
}

# Test 14: choose_mev_stack prefers Commit-Boost over mev when both enabled
test_choose_mev_stack_precedence() {
    # Override service checks for deterministic test
    service_exists() {
        case "$1" in
            commit-boost-pbs|commit-boost-signer|ethgas|mev) return 0 ;;
            *) return 1 ;;
        esac
    }
    service_enabled() {
        case "$1" in
            commit-boost-pbs|commit-boost-signer|ethgas|mev) return 0 ;;
            *) return 1 ;;
        esac
    }

    local stack
    stack=$(choose_mev_stack)
    stack=$(echo "$stack" | tr '\n' ' ' | xargs)
    if [[ "$stack" == "commit-boost-pbs commit-boost-signer ethgas" ]]; then
        echo "  choose_mev_stack precedence is correct: $stack"
        return 0
    fi

    echo "  ERROR: unexpected stack result: $stack"
    return 1
}

# Test 15: require_cmd returns the documented exit code for missing commands
test_require_cmd_missing() {
    local output rc
    output="$(bash -c '
        set -Eeuo pipefail
        source "$1"
        require_cmd command_that_should_not_exist_12345
    ' _ "$PROJECT_ROOT/lib/common_functions.sh" 2>&1)" || rc=$?

    if [[ "${rc:-0}" -ne 2 ]]; then
        echo "  ERROR: require_cmd returned ${rc:-0} instead of 2"
        printf '%s\n' "$output"
        return 1
    fi

    if [[ "$output" != *"missing required command"* ]]; then
        echo "  ERROR: require_cmd did not print the standard error"
        printf '%s\n' "$output"
        return 1
    fi

    echo "  require_cmd reports missing commands with exit code 2"
    return 0
}

# Test 16: cron helpers replace and remove lines by marker
test_cron_helpers_by_marker() {
    local temp_root fake_bin state_file output
    temp_root="$(mktemp -d)"
    fake_bin="$temp_root/bin"
    state_file="$temp_root/crontab.state"
    mkdir -p "$fake_bin"

    cat > "$fake_bin/crontab" <<'EOF'
#!/bin/bash
set -Eeuo pipefail
state_file="${CRONTAB_STATE_FILE:?missing CRONTAB_STATE_FILE}"
case "${1:-}" in
    -l)
        if [[ -f "$state_file" ]]; then
            cat "$state_file"
        fi
        ;;
    -)
        cat > "$state_file"
        ;;
    *)
        cat "$1" > "$state_file"
        ;;
esac
EOF
    chmod +x "$fake_bin/crontab"

    PATH="$fake_bin:$PATH" CRONTAB_STATE_FILE="$state_file" bash -c '
        set -Eeuo pipefail
        source "$1"
        printf "%s\n" "0 1 * * * keep-this # other" "15 9 * * * old # eth2qs-cli-pr-watch" > "$2"
        cron_replace_by_marker "eth2qs-cli-pr-watch" "30 9 * * * new # eth2qs-cli-pr-watch"
        cron_remove_by_marker "eth2qs-cli-pr-watch"
        cat "$2"
    ' _ "$PROJECT_ROOT/lib/common_functions.sh" "$state_file" > "$temp_root/output.txt"

    output="$(cat "$temp_root/output.txt")"
    rm -rf "$temp_root"

    if [[ "$output" != *"0 1 * * * keep-this # other"* ]]; then
        echo "  ERROR: cron helper removed unrelated lines"
        return 1
    fi

    if [[ "$output" == *"eth2qs-cli-pr-watch"* ]]; then
        echo "  ERROR: cron helper did not remove marker lines"
        return 1
    fi

    echo "  cron helpers replace and remove marker lines correctly"
    return 0
}

# Test 17: doctor checks mev service unit name (not mev-boost)
test_doctor_mev_service_name() {
    if grep -q 'record_service_health "mev" "MEV-Boost (mev)"' "$PROJECT_ROOT/install/utils/doctor.sh" && \
       ! grep -q 'check_service "mev-boost"' "$PROJECT_ROOT/install/utils/doctor.sh"; then
        echo "  doctor.sh uses correct mev service unit name"
        return 0
    fi

    echo "  ERROR: doctor.sh MEV service check is inconsistent"
    return 1
}

# Test 18: merge_client_config reports jq failure instead of success with partial output
test_merge_client_config_reports_json_failure() {
    local tmp fake_bin output
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    fake_bin="$tmp/bin"
    mkdir -p "$fake_bin"
    cat > "$fake_bin/jq" <<'SH'
#!/bin/bash
printf '{"partial":'
exit 2
SH
    chmod +x "$fake_bin/jq"
    printf '{"base":true}\n' > "$tmp/base.json"
    printf '{"custom":true}\n' > "$tmp/custom.json"
    output="$tmp/merged.json"

    if PATH="$fake_bin:$PATH" merge_client_config "Test" "main" \
        "$tmp/base.json" "$tmp/custom.json" "$output" >/dev/null 2>&1; then
        echo "  ERROR: merge_client_config succeeded despite jq failing"
        return 1
    fi
    if [[ -e "$output" ]]; then
        echo "  ERROR: merge_client_config left partial output behind after jq failure"
        return 1
    fi
    echo "  merge_client_config fails cleanly and removes partial output"
    return 0
}

# Test 18b: failed jq merge must preserve an existing working output file
test_merge_client_config_preserves_existing_output_on_failure() {
    local tmp fake_bin output
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    fake_bin="$tmp/bin"
    mkdir -p "$fake_bin"
    cat > "$fake_bin/jq" <<'SH'
#!/bin/bash
printf '{"partial":'
exit 2
SH
    chmod +x "$fake_bin/jq"
    printf '{"base":true}\n' > "$tmp/base.json"
    printf '{"custom":true}\n' > "$tmp/custom.json"
    output="$tmp/merged.json"
    printf '{"old":"working"}\n' > "$output"

    if PATH="$fake_bin:$PATH" merge_client_config "Test" "main" \
        "$tmp/base.json" "$tmp/custom.json" "$output" >/dev/null 2>&1; then
        echo "  ERROR: merge_client_config succeeded despite jq failing"
        return 1
    fi
    if [[ "$(cat "$output" 2>/dev/null)" != '{"old":"working"}' ]]; then
        echo "  ERROR: failed jq merge deleted or corrupted existing output"
        return 1
    fi
    if compgen -G "${output}.tmp.*" >/dev/null; then
        echo "  ERROR: merge_client_config left temporary files behind"
        return 1
    fi
    echo "  failed jq merge preserved existing output and cleaned temp files"
    return 0
}

# Test 18c: merge must preserve mode/owner and follow symlinks
test_merge_client_config_preserves_mode_and_symlink() {
    local tmp base custom output target
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    base="$tmp/base.json"
    custom="$tmp/custom.json"
    printf '{"base":true}\n' > "$base"
    printf '{"custom":true}\n' > "$custom"

    output="$tmp/merged.json"
    printf '{"old":true}\n' > "$output"
    chmod 640 "$output"
    if ! merge_client_config "Test" "main" "$base" "$custom" "$output" >/dev/null 2>&1; then
        echo "  ERROR: merge_client_config failed for a regular output file"
        return 1
    fi
    if [[ "$(stat -c '%a' "$output")" != "640" ]]; then
        echo "  ERROR: merge_client_config changed the output mode"
        return 1
    fi
    if [[ "$(stat -c '%u:%g' "$output")" != "$(id -u):$(id -g)" ]]; then
        echo "  ERROR: merge_client_config changed the output owner"
        return 1
    fi
    if ! jq -e '.base and .custom' "$output" >/dev/null; then
        echo "  ERROR: merge_client_config did not write the merged content"
        return 1
    fi

    target="$tmp/real.json"
    output="$tmp/link.json"
    printf '{"old":true}\n' > "$target"
    chmod 640 "$target"
    ln -s "$target" "$output"
    if ! merge_client_config "Test" "main" "$base" "$custom" "$output" >/dev/null 2>&1; then
        echo "  ERROR: merge_client_config failed for a symlinked output file"
        return 1
    fi
    if [[ ! -L "$output" ]]; then
        echo "  ERROR: merge_client_config replaced the symlink with a regular file"
        return 1
    fi
    if [[ "$(readlink "$output")" != "$target" ]]; then
        echo "  ERROR: merge_client_config changed the symlink target"
        return 1
    fi
    if [[ "$(stat -c '%a' "$target")" != "640" ]]; then
        echo "  ERROR: merge_client_config changed the symlink target mode"
        return 1
    fi
    if [[ "$(stat -c '%u:%g' "$target")" != "$(id -u):$(id -g)" ]]; then
        echo "  ERROR: merge_client_config changed the symlink target owner"
        return 1
    fi
    if ! jq -e '.base and .custom' "$target" >/dev/null; then
        echo "  ERROR: merge_client_config did not update the symlink target"
        return 1
    fi
    echo "  merge_client_config preserves mode and writes through symlinks"
    return 0
}

# Test 19: failed secure_download must not corrupt an existing output file
test_secure_download_preserves_output_on_failure() {
    local tmp fake_bin output
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    fake_bin="$tmp/bin"
    mkdir -p "$fake_bin"
    cat > "$fake_bin/wget" <<'SH'
#!/bin/bash
out=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -O) out="$2"; shift 2 ;;
        *) shift ;;
    esac
done
printf 'partial-corrupt-data\n' > "$out"
exit 1
SH
    cat > "$fake_bin/sleep" <<'SH'
#!/bin/sh
exit 0
SH
    chmod +x "$fake_bin/wget" "$fake_bin/sleep"
    output="$tmp/download.bin"
    printf 'existing-good-data\n' > "$output"

    if PATH="$fake_bin:$PATH" bash -c '
        set -Eeuo pipefail
        source "$1"
        secure_download "https://example.invalid/file" "$2" 2
    ' _ "$PROJECT_ROOT/lib/common_functions.sh" "$output" >/dev/null 2>&1; then
        echo "  ERROR: secure_download succeeded despite wget failing"
        return 1
    fi
    if [[ "$(cat "$output")" != "existing-good-data" ]]; then
        echo "  ERROR: failed secure_download corrupted existing output"
        return 1
    fi
    if compgen -G "${output}.tmp.*" >/dev/null; then
        echo "  ERROR: secure_download left temporary files behind"
        return 1
    fi
    echo "  failed secure_download preserved existing output and cleaned temp files"
    return 0
}

# Test 20: TCP probe must not lose a match to SIGPIPE on a large ss listing
test_tcp_port_probe_survives_large_ss_listing() {
    local tmp fake_bin
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    fake_bin="$tmp/bin"
    mkdir -p "$fake_bin"
    cat > "$fake_bin/ss" <<'SH'
#!/bin/bash
echo "State Recv-Q Send-Q Local Address:Port Peer Address:Port Process"
echo "LISTEN 0 4096 127.0.0.1:8551 0.0.0.0:*"
awk 'BEGIN { for (i = 0; i < 20000; i++) printf "LISTEN 0 0 10.0.0.%d:9 0.0.0.0:*\n", i }'
SH
    cat > "$fake_bin/timeout" <<'SH'
#!/bin/sh
exit 1
SH
    chmod +x "$fake_bin/ss" "$fake_bin/timeout"

    if ! PATH="$fake_bin:$PATH" _check_tcp_port_listening "127.0.0.1" "8551" >/dev/null 2>&1; then
        echo "  ERROR: listening port reported closed with large ss output"
        return 1
    fi
    echo "  TCP port probe handles large ss listings"
    return 0
}

# Test 21: validate_user_input must keep the legacy (input, pattern, max_length)
# form used by select_clients.sh, not just (input, max_length, min_length).
test_validate_user_input_pattern_form() {
    local tmp err
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    err="$tmp/err"

    validate_user_input "a" "^[abc]$" 1 || { echo "  ERROR: valid pattern input rejected"; return 1; }
    if validate_user_input "z" "^[abc]$" 1 2>"$err"; then
        echo "  ERROR: input outside pattern accepted"
        return 1
    fi
    if [[ -s "$err" ]]; then
        echo "  ERROR: pattern form leaked a shell error: $(cat "$err")"
        return 1
    fi
    if validate_user_input "abcd" "^[abc]$" 1; then
        echo "  ERROR: over-long pattern input accepted"
        return 1
    fi

    validate_user_input "test123" 10 3 || { echo "  ERROR: valid length input rejected"; return 1; }
    if validate_user_input "thisinputistoolong" 10 1; then
        echo "  ERROR: over-long length input accepted"
        return 1
    fi
    echo "  validate_user_input supports pattern and length forms"
    return 0
}

test_log_error_reaches_terminal_when_captured() {
    local tmp
    tmp="$(mktemp -d)"
    bash -c 'source "$1"; captured=$(log_error "boom")' _ "$PROJECT_ROOT/lib/common_functions.sh" >"$tmp/out" 2>"$tmp/err"
    if [[ -s "$tmp/err" ]] && ! grep -q "boom" "$tmp/out"; then
        rm -rf "$tmp"
        return 0
    fi
    rm -rf "$tmp"
    echo "  ERROR: log_error output was captured instead of reaching the terminal"
    return 1
}

test_log_warn_reaches_terminal_when_captured() {
    local tmp
    tmp="$(mktemp -d)"
    bash -c 'source "$1"; captured=$(log_warn "careful")' _ "$PROJECT_ROOT/lib/common_functions.sh" >"$tmp/out" 2>"$tmp/err"
    if [[ -s "$tmp/err" ]] && ! grep -q "careful" "$tmp/out"; then
        rm -rf "$tmp"
        return 0
    fi
    rm -rf "$tmp"
    echo "  ERROR: log_warn output was captured instead of reaching the terminal"
    return 1
}

# Main test execution
test_ensure_jwt_secret_trace_hides_secret() {
    local temp_dir secret trace
    temp_dir="$(mktemp -d)"
    secret="$(printf 'ab%.0s' {1..32})"
    printf '0x%s\n' "$secret" > "$temp_dir/jwt.hex"
    trace="$( (set -x; ensure_jwt_secret "$temp_dir/jwt.hex") 2>&1 )"
    rm -rf "$temp_dir"
    [[ "$trace" == *"ensure_jwt_secret"* && "$trace" != *"$secret"* ]]
}

main() {
    echo "=========================================="
    echo "Common Functions Test Suite"
    echo "Testing new functions for runtime issues"
    echo "=========================================="
    
    # Run all tests
    run_test "get_latest_release with valid repo" test_get_latest_release_valid
    run_test "get_latest_release with invalid repo" test_get_latest_release_invalid
    run_test "extract_archive with tar.gz" test_extract_archive_targz
    run_test "extract_archive with strip-components" test_extract_archive_strip
    run_test "extract_archive rejects backslash symlink escape" test_extract_archive_backslash_symlink_escape
    run_test "extract_archive rejects forward symlink chain escape" test_extract_archive_rejects_forward_symlink_chain_escape
    run_test "validate_menu_choice with valid input" test_validate_menu_choice_valid
    run_test "validate_menu_choice with invalid input" test_validate_menu_choice_invalid
    run_test "validate_menu_choice with non-numeric input" test_validate_menu_choice_nonnumeric
    run_test "stop_all_services doesn't crash" test_stop_all_services
    run_test "download_file calls secure_download" test_download_file_calls_secure
    run_test "check_system_compatibility works without root" test_check_system_compatibility_nonroot
    run_test "getent for SUDO_USER home (regression)" test_getent_for_sudo_user
    run_test "service registry contains expected units" test_service_registry_contains_expected
    run_test "service helper functions exist" test_service_helpers_exist
    run_test "choose_mev_stack precedence (regression)" test_choose_mev_stack_precedence
    run_test "require_cmd missing command returns 2" test_require_cmd_missing
    run_test "cron helpers replace/remove by marker" test_cron_helpers_by_marker
    run_test "doctor uses mev unit name (regression)" test_doctor_mev_service_name
    run_test "merge_client_config reports jq failure" test_merge_client_config_reports_json_failure
    run_test "merge_client_config preserves existing output on failure" test_merge_client_config_preserves_existing_output_on_failure
    run_test "merge_client_config preserves mode and symlink" test_merge_client_config_preserves_mode_and_symlink
    run_test "secure_download preserves output on failure" test_secure_download_preserves_output_on_failure
    run_test "TCP port probe survives large ss listing" test_tcp_port_probe_survives_large_ss_listing
    run_test "validate_user_input supports pattern and length forms" test_validate_user_input_pattern_form
    run_test "log_error reaches the terminal when captured" test_log_error_reaches_terminal_when_captured
    run_test "log_warn reaches the terminal when captured" test_log_warn_reaches_terminal_when_captured
    run_test "bash -x does not print the JWT secret" test_ensure_jwt_secret_trace_hides_secret

    print_summary

}

# Run tests
main
