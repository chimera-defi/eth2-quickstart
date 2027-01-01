#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

DEPS_SCRIPT="$PROJECT_ROOT/install/utils/install_dependencies.sh"

setup_deps_sandbox() {
    local work="$1"
    mkdir -p "$work/repo/install/utils" "$work/repo/lib" "$work/bin" \
        "$work/home/.ethstaker-deposit-cli-venv/bin"
    cp "$DEPS_SCRIPT" "$work/repo/install/utils/install_dependencies.sh"
    cat > "$work/repo/lib/common_functions.sh" <<'SH'
log_info() { echo "[INFO] $*"; }
log_warn() { echo "[WARN] $*"; }
log_error() { echo "[ERROR] $*" >&2; }
is_docker() { return 0; }
SH
    touch "$work/home/.ethstaker-deposit-cli-venv/bin/python"
    chmod +x "$work/home/.ethstaker-deposit-cli-venv/bin/python"
    cat > "$work/bin/sudo" <<'SH'
#!/bin/sh
printf 'sudo %s\n' "$*" >> "${CALL_LOG:?}"
exit 0
SH
    cat > "$work/bin/curl" <<'SH'
#!/bin/sh
printf 'curl %s\n' "$*" >> "${CALL_LOG:?}"
out=""
url=""
prev=""
for a in "$@"; do
    if [ "$prev" = "-o" ]; then out="$a"; fi
    case "$a" in http*) url="$a" ;; esac
    prev="$a"
done
if [ -n "$out" ]; then
    body='#!/bin/sh
exit 0'
    if [ "${url%.sha256}" != "$url" ]; then
        printf '%s  *rustup-init\n' "$(printf '%s\n' "$body" | sha256sum | awk '{print $1}')" > "$out"
    else
        printf '%s\n' "$body" > "$out"
    fi
fi
exit 0
SH
    cat > "$work/bin/timedatectl" <<'SH'
#!/bin/sh
printf 'timedatectl %s\n' "$*" >> "${CALL_LOG:?}"
exit 0
SH
    # Stub go too: otherwise install_ethdo runs a real `go install` on hosts that
    # have go (e.g. CI runners), which is slow, needs the network, and leaves a
    # read-only module cache under $HOME that the RETURN cleanup cannot remove.
    cat > "$work/bin/go" <<'SH'
#!/bin/sh
exit 0
SH
    chmod +x "$work/bin/sudo" "$work/bin/curl" "$work/bin/timedatectl" "$work/bin/go"
    chmod 755 "$work"
    if [[ $(id -u) -eq 0 ]]; then
        chown -R nobody:nogroup "$work/home" "$work/bin"
    fi
}

run_deps() {
    local work="$1"
    shift
    local cmd
    printf -v cmd 'HOME=%q PATH=%q CALL_LOG=%q CI_E2E=true bash %q --production' \
        "$work/home" "$work/bin:/usr/bin:/bin" "$work/home/calls" \
        "$work/repo/install/utils/install_dependencies.sh"
    if [[ $(id -u) -eq 0 ]]; then
        su -s /bin/bash nobody -c "$cmd"
    else
        eval "$cmd"
    fi
}

test_production_runs_phase1_and_phase2_once() {
    local work output
    work="$(mktemp -d)"
    # Read-only caches (e.g. a Go module cache) defeat a plain rm; make the tree
    # writable first so the RETURN cleanup cannot turn a passing test into a failure.
    trap 'chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work" 2>/dev/null || true' RETURN
    setup_deps_sandbox "$work"
    output="$(run_deps "$work" 2>&1)"
    printf '%s\n' "$output" | grep -Fq "Installing Phase 1 system packages"
    printf '%s\n' "$output" | grep -Fq "Installing Phase 2 user-level tools"
    printf '%s\n' "$output" | grep -Fq "All production dependencies installed successfully"
    [[ "$(grep -c 'apt-get update' "$work/home/calls")" -eq 1 ]]
    [[ "$(grep -c '^curl ' "$work/home/calls")" -eq 2 ]]
}

test_production_uses_phase2_cargo_skip() {
    local work output
    work="$(mktemp -d)"
    # Read-only caches (e.g. a Go module cache) defeat a plain rm; make the tree
    # writable first so the RETURN cleanup cannot turn a passing test into a failure.
    trap 'chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work" 2>/dev/null || true' RETURN
    setup_deps_sandbox "$work"
    cat > "$work/bin/cargo" <<'SH'
#!/bin/sh
exit 0
SH
    chmod +x "$work/bin/cargo"
    output="$(run_deps "$work" 2>&1)"
    printf '%s\n' "$output" | grep -Fq "Rust already installed"
    if grep -q '^curl ' "$work/home/calls"; then
        return 1
    fi
}

test_production_has_single_phase_implementation() {
    local body
    body="$(sed -n '/^install_production() {/,/^}/p' "$DEPS_SCRIPT")"
    printf '%s\n' "$body" | grep -Fq 'install_phase1'
    printf '%s\n' "$body" | grep -Fq 'install_phase2'
    if printf '%s\n' "$body" | grep -Eq 'install_phase1_apt_stack|install_snap_tools|install_rust_toolchain|configure_time_sync'; then
        return 1
    fi
}

run_test "production delegates to phase1 and phase2 once" test_production_runs_phase1_and_phase2_once
run_test "production uses phase2 cargo skip" test_production_uses_phase2_cargo_skip
run_test "production has single phase implementation" test_production_has_single_phase_implementation

print_summary
