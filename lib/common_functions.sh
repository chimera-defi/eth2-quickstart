#!/bin/bash

# Common functions library for Ethereum client installation scripts
# This library contains shared functions to reduce code duplication

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color
export BLUE  # Used by doctor.sh, run_manifest.sh

# =============================================================================
# CORE UTILITY FUNCTIONS
# =============================================================================

# Logging functions
log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1" >&2
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1" >&2
}

# Check if running as correct user
check_user() {
    local expected_user="$1"
    if [[ $(whoami) != "$expected_user" ]]; then
        log_error "This script should be run as user: $expected_user"
        exit 1
    fi
}

# Create directory if it doesn't exist
ensure_directory() {
    local dir="$1"
    if [[ ! -d "$dir" ]]; then
        log_info "Creating directory: $dir"
        mkdir -p "$dir"
    fi
}

# Check if command exists
command_exists() {
    command -v "$1" >/dev/null 2>&1
}

# Check if required command exists, printing a consistent error on failure.
require_cmd() {
    local cmd="$1"
    if ! command_exists "$cmd"; then
        log_error "missing required command: $cmd"
        return 2
    fi
}

# Filter crontab content to remove entries containing a marker.
cron_filter_by_marker() {
    local marker="$1"
    awk -v marker="$marker" 'index($0, marker) == 0'
}

# Remove all cron entries containing a marker if any are present.
cron_remove_by_marker() {
    local marker="$1"
    local existing_crontab filtered_crontab

    existing_crontab="$(crontab -l 2>/dev/null || true)"
    filtered_crontab="$(printf '%s\n' "$existing_crontab" | cron_filter_by_marker "$marker")"

    if [[ "$filtered_crontab" == "$existing_crontab" ]]; then
        return 0
    fi

    printf '%s\n' "$filtered_crontab" | crontab -
}

# Replace cron entries containing a marker with a single desired line.
cron_replace_by_marker() {
    local marker="$1"
    local cron_line="$2"
    local existing_crontab filtered_crontab

    existing_crontab="$(crontab -l 2>/dev/null || true)"
    filtered_crontab="$(printf '%s\n' "$existing_crontab" | cron_filter_by_marker "$marker")"

    {
        printf '%s\n' "$filtered_crontab"
        printf '%s\n' "$cron_line"
    } | awk 'NF' | crontab -
}

# Validate a dotted-quad IPv4 address (no leading zeros; each octet 0-255).
is_valid_ipv4() {
    local ip="$1" octet
    local -a octets=()
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS=.
    read -r -a octets <<< "$ip"
    [[ ${#octets[@]} -eq 4 ]] || return 1
    for octet in "${octets[@]}"; do
        [[ "$octet" =~ ^(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])$ ]] || return 1
    done
}

# Validate a TCP/UDP port number (1-65535, no leading zeros/whitespace).
is_valid_port() {
    local port="$1"
    [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] || return 1
    (( port >= 1 && port <= 65535 ))
}

# A valid fee recipient is 0x + 40 hex characters and not the zero address.
is_valid_fee_recipient() {
    local addr="${1:-}"
    [[ "$addr" =~ ^0x[0-9a-fA-F]{40}$ ]] || return 1
    [[ "${addr,,}" != "0x0000000000000000000000000000000000000000" ]]
}

_save_fee_recipient() {
    local value="$1"
    local root config quoted tmp
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    config="$root/config/user_config.env"
    mkdir -p "$root/config" || return 1
    quoted="'${value//\'/\'\\\'\'}'"
    tmp="$(mktemp "${config}.XXXXXX")" || return 1
    # Each step is checked: callers run this where errexit is off.
    if [[ -f "$config" ]]; then
        # grep exits 1 when no line is left to copy, 2 on a real error.
        grep -vE '^[[:space:]]*(export[[:space:]]+)?FEE_RECIPIENT=' "$config" > "$tmp" || [[ $? -eq 1 ]] ||
            { rm -f "$tmp"; return 1; }
        # mktemp makes 0600 and, under sudo, root-owned; keep the file's own owner and mode.
        chown --reference="$config" "$tmp" 2>/dev/null || true
        chmod --reference="$config" "$tmp" || { rm -f "$tmp"; return 1; }
    else
        { printf '# User Configuration for Eth2 Quick Start\n' > "$tmp" && chmod 644 "$tmp"; } ||
            { rm -f "$tmp"; return 1; }
    fi
    { printf 'export FEE_RECIPIENT=%s\n' "$quoted" >> "$tmp" && mv "$tmp" "$config"; } ||
        { rm -f "$tmp"; return 1; }
}

# Ensure FEE_RECIPIENT is a non-zero 0x address. Prompt on a terminal and persist
# to config/user_config.env; with no terminal, or ETH2_NON_INTERACTIVE set, fail
# with the exact line to add.
require_fee_recipient() {
    local value="${FEE_RECIPIENT:-}"
    local config input_source="" root

    if is_valid_fee_recipient "$value"; then
        export FEE_RECIPIENT="$value"
        return 0
    fi

    # An unattended run must not wait on a prompt, even with a terminal attached.
    if [[ ! "${ETH2_NON_INTERACTIVE:-}" =~ ^(1|true|TRUE|yes|YES)$ ]]; then
        if [[ -t 0 ]]; then
            input_source="stdin"
        elif { : < /dev/tty; } 2>/dev/null; then
            input_source="tty"
        fi
    fi

    if [[ -n "$input_source" ]]; then
        while true; do
            printf 'Enter your ETH fee recipient address (0x + 40 hex chars, not zero): ' >&2
            # End of input (Ctrl-D, closed terminal) falls through to the error.
            if [[ "$input_source" == "tty" ]]; then
                IFS= read -r value < /dev/tty || break
            else
                IFS= read -r value || break
            fi
            if is_valid_fee_recipient "$value"; then
                export FEE_RECIPIENT="$value"
                if ! _save_fee_recipient "$value"; then
                    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
                    log_error "Could not save FEE_RECIPIENT to $root/config/user_config.env"
                    return 1
                fi
                return 0
            fi
            log_warn "Invalid fee recipient: must be 0x followed by 40 hex characters and not the zero address."
        done
        printf '\n' >&2
    fi

    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    config="$root/config/user_config.env"
    log_error "FEE_RECIPIENT is missing or invalid: must be 0x followed by 40 hex characters and not the zero address."
    log_error "Add this exact line to $config:"
    printf "export FEE_RECIPIENT='0x<40 hex characters>'\n" >&2
    return 1
}

# Detect this host's external/public IPv4 address at install time.
# Tries three independent endpoints with a timeout each; validates the
# result is a well-formed IPv4 before echoing it. Echoes nothing on failure
# so callers can safely test -z and fall back gracefully.
detect_external_ip() {
    local ip _url
    for _url in https://v4.ident.me https://api.ipify.org https://ifconfig.me/ip; do
        ip="$(curl -s -m 10 "$_url" 2>/dev/null | tr -d '[:space:]' || true)"
        if is_valid_ipv4 "$ip"; then
            echo "$ip"
            return 0
        fi
    done
}

# Check if running inside Docker/container (/.dockerenv or cgroup)
is_docker() {
    [[ -f /.dockerenv ]] || grep -qE 'docker|containerd' /proc/1/cgroup 2>/dev/null
}

# Ensure /root/.ssh/authorized_keys exists when in Docker and empty (E2E only; is_docker guard)
# Dockerfile/ci_test keys may not persist with systemd-as-init; run_1 creates as fallback
ensure_docker_e2e_keys() {
    if is_docker && [[ ! -s /root/.ssh/authorized_keys ]]; then
        mkdir -p /root/.ssh
        printf '%s\n' "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI test-key-for-e2e" > /root/.ssh/authorized_keys
        chmod 600 /root/.ssh/authorized_keys
    fi
}

# =============================================================================
# SYSTEM CHECK FUNCTIONS
# =============================================================================

# Check if port is in use (with fallback for missing ss)
check_port() {
    local port="$1"
    
    # Try ss first (most common). Cache the socket listing for the current shell
    # so probing several ports (doctor, MEV tests) does not spawn ss once per port.
    if command_exists ss; then
        if [[ -z "${_ETH2QS_SS_LISTING+x}" ]]; then
            _ETH2QS_SS_LISTING="$(ss -tlnp 2>/dev/null || true)"
        fi
        grep -q ":$port " <<< "$_ETH2QS_SS_LISTING" && return 0
    # Fall back to netstat
    elif command_exists netstat; then
        local netstat_listing=""
        netstat_listing="$(netstat -tlnp 2>/dev/null || true)"
        grep -q ":$port " <<< "$netstat_listing" && return 0
    # Last resort: check /proc/net/tcp
    elif [[ -f /proc/net/tcp ]]; then
        local hex_port
        hex_port=$(printf '%04X' "$port")
        grep -q ":$hex_port" /proc/net/tcp 2>/dev/null && return 0
    fi
    
    return 1
}

# Check if systemd service exists and get status
# Returns: running, stopped, disabled, not_installed
check_service_status() {
    local service="$1"
    local show_output key value
    local load_state="" active_state="" unit_file_state=""

    # Fast path: one `systemctl show` call instead of a full list-unit-files scan
    # plus is-active/is-enabled (list-unit-files took 1-2s per call, so doctor and
    # plan spent 5-10s probing a handful of units). Fall back to the listing path
    # below when show returns no data (stubs, non-systemd hosts).
    show_output="$(systemctl show "$service" -p LoadState -p ActiveState -p UnitFileState 2>/dev/null || true)"
    if [[ -n "$show_output" ]]; then
        while IFS='=' read -r key value; do
            case "$key" in
                LoadState) load_state="$value" ;;
                ActiveState) active_state="$value" ;;
                UnitFileState) unit_file_state="$value" ;;
            esac
        done <<< "$show_output"
    fi
    if [[ -n "$load_state" ]]; then
        _service_status_from_show_props "$load_state" "$active_state" "$unit_file_state"
        return
    fi

    # service_exists captures the listing before matching: piping list-unit-files
    # into `grep -q` races under pipefail (SIGPIPE 141 made installed units read as
    # "not_installed", 23/40 calls on a live node). It also matches the dot in
    # "${service}.service" literally.
    if ! service_exists "$service"; then
        echo "not_installed"
        return
    fi

    if systemctl is-active --quiet "$service" 2>/dev/null; then
        echo "running"
    elif systemctl is-enabled --quiet "$service" 2>/dev/null; then
        echo "stopped"
    else
        echo "disabled"
    fi
}

# Map one `systemctl show` property block to the check_service_status() vocabulary.
_service_status_from_show_props() {
    local load_state="$1"
    local active_state="$2"
    local unit_file_state="$3"

    if [[ "$load_state" == "not-found" ]]; then
        echo "not_installed"
        return
    fi
    case "$active_state" in
        active|reloading|refreshing)
            echo "running"
            return
            ;;
    esac
    case "$unit_file_state" in
        enabled|enabled-runtime|linked|linked-runtime|alias|static|indirect|generated|transient)
            echo "stopped"
            ;;
        *)
            echo "disabled"
            ;;
    esac
}

# Batch form of check_service_status: prints "service=status" for each argument
# using one `systemctl show` call. Falls back to per-service probes when show
# returns no usable data (stubs, non-systemd hosts).
check_service_statuses() {
    local service line key value
    local current_id="" load_state="" active_state="" unit_file_state=""
    local show_output=""
    local -A states=()
    local -A seen=()

    if [[ $# -eq 0 ]]; then
        return 0
    fi

    show_output="$(systemctl show "$@" -p Id -p LoadState -p ActiveState -p UnitFileState 2>/dev/null || true)"
    if [[ -n "$show_output" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            if [[ -z "${line//[[:space:]]/}" ]]; then
                if [[ -n "$current_id" ]]; then
                    service="${current_id%.service}"
                    states["$service"]="$(_service_status_from_show_props "$load_state" "$active_state" "$unit_file_state")"
                    seen["$service"]=1
                fi
                current_id="" load_state="" active_state="" unit_file_state=""
                continue
            fi
            IFS='=' read -r key value <<< "$line"
            case "$key" in
                Id) current_id="$value" ;;
                LoadState) load_state="$value" ;;
                ActiveState) active_state="$value" ;;
                UnitFileState) unit_file_state="$value" ;;
            esac
        done <<< "$show_output"
        if [[ -n "$current_id" ]]; then
            service="${current_id%.service}"
            states["$service"]="$(_service_status_from_show_props "$load_state" "$active_state" "$unit_file_state")"
            seen["$service"]=1
        fi
    fi

    for service in "$@"; do
        if [[ -n "${seen[$service]:-}" ]]; then
            printf '%s=%s\n' "$service" "${states[$service]}"
        else
            printf '%s=%s\n' "$service" "$(check_service_status "$service")"
        fi
    done
}

# Detect hardware profile based on RAM
detect_hardware_profile() {
    local total_ram_gb
    total_ram_gb=$(free -g | awk 'NR==2{print $2}')
    
    if [[ $total_ram_gb -ge 32 ]]; then
        echo "high"
    elif [[ $total_ram_gb -ge 16 ]]; then
        echo "mid"
    else
        echo "low"
    fi
}

# Get recommended clients based on hardware profile
get_recommended_clients() {
    local profile="$1"
    
    case "$profile" in
        "high")
            echo "reth lighthouse"
            ;;
        "mid")
            echo "geth prysm"
            ;;
        "low")
            echo "nimbus_eth1 nimbus"
            ;;
        *)
            echo "geth prysm"
            ;;
    esac
}

# =============================================================================
# WHIPTAIL TUI HELPERS
# =============================================================================

# Show whiptail message box
# Uses </dev/tty so whiptail reads from terminal when script is run via "curl | bash"
whiptail_msg() {
    local title="${1:-Eth2 Quick Start}"
    local message="$2"
    local height="${3:-12}"
    local width="${4:-70}"
    
    whiptail --title "$title" --msgbox "$message" "$height" "$width" </dev/tty
}

# Show whiptail yes/no dialog
# Returns 0 for yes, 1 for no
# Uses </dev/tty so whiptail reads from terminal when script is run via "curl | bash"
whiptail_yesno() {
    local title="${1:-Eth2 Quick Start}"
    local message="$2"
    local height="${3:-12}"
    local width="${4:-70}"
    
    whiptail --title "$title" --yesno "$message" "$height" "$width" </dev/tty
}

# =============================================================================
# DOWNLOAD FUNCTIONS
# =============================================================================

github_latest_release_json() {
    local repo="$1"
    local release_url="https://api.github.com/repos/${repo}/releases/latest"
    local response=""
    local curl_opts=(-sfL --retry 3 --retry-delay 2 --retry-all-errors)
    local attempt token="" auth_config=""
    local xtrace_was_on=false
    case $- in *x*) xtrace_was_on=true ;; esac
    # A traced run (bash -x) would print the token on assignment and in printf.
    { set +x; } 2>/dev/null
    token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
    if [[ -n "$token" ]]; then
        if [[ "$token" == *$'\n'* || "$token" == *'"'* || "$token" == *\\* ]]; then
            log_error "Refusing to use an auth token containing quotes, backslashes, or newlines"
            unset token
            if [[ "$xtrace_was_on" == true ]]; then set -x; fi
            return 1
        fi
    fi

    if ! command_exists curl; then
        log_error "curl is not installed"
        unset token
        if [[ "$xtrace_was_on" == true ]]; then set -x; fi
        return 1
    fi

    if [[ -n "$token" ]]; then
        # Pass the Authorization header via a private curl config file instead of
        # argv so the token is not exposed in /proc/<pid>/cmdline or ps and remains
        # available across retries.
        if ! auth_config="$(mktemp)"; then
            log_error "Failed to create temporary curl config"
            unset token
            if [[ "$xtrace_was_on" == true ]]; then set -x; fi
            return 1
        fi
        if ! chmod 600 "$auth_config" || ! printf 'header = "Authorization: Bearer %s"\n' "$token" > "$auth_config"; then
            rm -f "$auth_config" 2>/dev/null || true
            log_error "Failed to prepare temporary curl config"
            unset token
            if [[ "$xtrace_was_on" == true ]]; then set -x; fi
            return 1
        fi
        unset token
        curl_opts+=(--config "$auth_config")
    fi
    if [[ "$xtrace_was_on" == true ]]; then set -x; fi

    for attempt in 1 2 3; do
        if response=$(curl "${curl_opts[@]}" "$release_url" 2>/dev/null) && [[ -n "$response" ]]; then
            if [[ -n "$auth_config" ]]; then
                rm -f "$auth_config" 2>/dev/null || true
            fi
            echo "$response"
            return 0
        fi
        sleep "$attempt"
    done

    if [[ -n "$auth_config" ]]; then
        rm -f "$auth_config" 2>/dev/null || true
    fi
    return 1
}

# Get latest release version from GitHub
# Uses GITHUB_TOKEN or GH_TOKEN if set (avoids 60/hr rate limit in CI)
get_latest_release() {
    local repo="$1"
    local version
    local response

    if ! response=$(github_latest_release_json "$repo"); then
        log_warn "Could not fetch latest release for $repo (API request failed)"
        return 1
    fi

    version=$(printf '%s\n' "$response" | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
    if [[ -n "$version" ]]; then
        echo "$version"
        return 0
    else
        log_warn "Could not parse version from GitHub API response for $repo"
        return 1
    fi
}

# Get download URL for a release asset matching a pattern (e.g. "nimbus-eth2_Linux_amd64")
# Use when asset filename includes commit hash or other variable parts
# Uses GITHUB_TOKEN or GH_TOKEN if set (avoids 60/hr rate limit in CI)
get_github_release_asset_url() {
    local repo="$1"
    local match_pattern="$2"
    local url
    local response

    if ! response=$(github_latest_release_json "$repo"); then
        return 1
    fi

    url=$(printf '%s\n' "$response" | grep -oE '"browser_download_url": "https://[^"]*'"${match_pattern}"'[^"]*"' | head -1 | sed 's/.*"\(https:\/\/[^"]*\)".*/\1/')
    if [[ -n "$url" ]]; then
        echo "$url"
        return 0
    fi
    return 1
}

# Reject archives with absolute paths, path traversal (..), unsafe links, or special files.
# Tar validation must account for --strip-components: stripping changes the depth of
# the extracted member, but tar does not rewrite relative symlink targets. A link
# that stayed inside the archive root before stripping can therefore escape after it.
_validate_archive_members() {
    local archive_file="$1"
    local strip_components="${2:-0}"
    python3 - "$archive_file" "$strip_components" <<'PYEOF'
import os
import stat
import sys
import tarfile
import zipfile

path = sys.argv[1]
strip_components = int(sys.argv[2])


def bad_name(name: str) -> bool:
    if not name or name.startswith(("/", "\\")):
        return True
    parts = name.replace("\\", "/").split("/")
    return ".." in parts


def _norm(name: str) -> str:
    # zip tooling has historically been given Windows-style names, so treat
    # backslash as a separator there. tar on Linux treats it as a literal
    # filename character, and --strip-components only counts "/" components;
    # normalizing it would make our model diverge from the real extraction.
    return name.replace("\\", "/") if path.endswith(".zip") else name


def bad_target(name: str, target: str, relative_to_member: bool) -> bool:
    if not target or target.startswith(("/", "\\")):
        return True
    t = _norm(target)
    if relative_to_member:
        base = os.path.dirname(_norm(name))
        norm = os.path.normpath(os.path.join(base, t))
    else:
        norm = os.path.normpath(t)
    return norm == ".." or norm.startswith("../") or os.path.isabs(norm)


def stripped_name(name: str) -> str:
    parts = _norm(name).split("/")
    if len(parts) <= strip_components:
        return ""
    return "/".join(parts[strip_components:])


def _resolve_parts(base, parts, symlinks):
    stack = list(base)
    pending = list(parts)
    hops = 0
    while pending:
        part = pending.pop(0)
        if part in ("", "."):
            continue
        if part == "..":
            if not stack:
                return None
            stack.pop()
            continue
        stack.append(part)
        key = "/".join(stack)
        if key in symlinks:
            stack.pop()
            pending = list(symlinks[key]) + pending
            hops += 1
            if hops > 100:
                return None
    return stack


def _resolve_path(name, symlinks):
    return _resolve_parts([], _norm(name).split("/"), symlinks)


def _link_parts(target):
    return [p for p in _norm(target).split("/") if p not in ("", ".")]


def _target_key(name, symlinks):
    parts = _link_parts(name)
    if not parts:
        return None
    parent = _resolve_parts([], parts[:-1], symlinks)
    if parent is None:
        return None
    return "/".join(parent + [parts[-1]])


def fail(message: str) -> None:
    sys.stderr.write(message + "\n")
    raise SystemExit(1)


if path.endswith((".tar.gz", ".tgz")):
    with tarfile.open(path, "r:*") as tf:
        symlinks = {}
        for member in tf.getmembers():
            if bad_name(member.name):
                fail(f"unsafe archive member name: {member.name!r}")
            extracted_name = stripped_name(member.name)
            if not extracted_name:
                continue
            if bad_name(extracted_name):
                fail(f"unsafe stripped archive member name: {member.name!r}")
            if member.issym():
                if (
                    not member.linkname
                    or member.linkname.startswith(("/", "\\"))
                    or bad_target(extracted_name, member.linkname, True)
                ):
                    fail(f"unsafe symlink in archive: {member.name!r} -> {member.linkname!r}")
                parent = _resolve_path(os.path.dirname(extracted_name), symlinks)
                if parent is None:
                    fail(f"unsafe symlink parent in archive: {member.name!r}")
                target = _resolve_parts(parent, _link_parts(member.linkname), symlinks)
                if target is None:
                    fail(f"symlink escapes archive root: {member.name!r} -> {member.linkname!r}")
                base = os.path.basename(extracted_name)
                if not base or base in (".", ".."):
                    fail(f"unsafe symlink name in archive: {member.name!r}")
                symlinks["/".join(parent + [base])] = _link_parts(member.linkname)
            elif member.islnk():
                # Hardlink targets are archive-rooted paths; reject absolute or
                # traversal targets before strip-components removes the leading
                # "/" or ".." segments that make them unsafe.
                if bad_name(member.linkname):
                    fail(f"unsafe hardlink in archive: {member.name!r} -> {member.linkname!r}")
                extracted_target = stripped_name(member.linkname)
                if not extracted_target or bad_target(extracted_target, extracted_target, False):
                    fail(f"unsafe hardlink in archive: {member.name!r} -> {member.linkname!r}")
                if _resolve_path(extracted_target, symlinks) is None:
                    fail(f"hardlink target escapes archive root: {member.name!r} -> {member.linkname!r}")
                resolved_name = _resolve_path(extracted_name, symlinks)
                if resolved_name is None:
                    fail(f"hardlink escapes archive root: {member.name!r} -> {member.linkname!r}")
                # A hardlink to a symlink is another name for the same symlink
                # inode, so it must participate in later chain resolution too.
                target_key = _target_key(extracted_target, symlinks)
                if target_key is not None and target_key in symlinks:
                    symlinks["/".join(resolved_name)] = list(symlinks[target_key])
                else:
                    symlinks.pop("/".join(resolved_name), None)
            else:
                resolved_name = _resolve_path(extracted_name, symlinks)
                if resolved_name is None:
                    fail(f"archive member escapes archive root: {member.name!r}")
                symlinks.pop("/".join(resolved_name), None)
            if not (member.isfile() or member.isdir() or member.issym() or member.islnk()):
                fail(f"unsupported special file in archive: {member.name!r}")
        # Links may point at symlinks that appear later in the archive; once the
        # whole member list is known, re-resolve every link against the final map.
        for name, target in list(symlinks.items()):
            parent = name.split("/")[:-1]
            if _resolve_parts(parent, list(target), symlinks) is None:
                fail(f"symlink leaves archive root or never ends: {name!r} -> {'/'.join(target)!r}")
elif path.endswith(".zip"):
    with zipfile.ZipFile(path) as zf:
        symlinks = {}
        members = []
        for info in zf.infolist():
            extracted_name = info.filename
            if bad_name(extracted_name):
                fail(f"unsafe archive member name: {info.filename!r}")
            mode = (info.external_attr >> 16) & 0o170000
            if stat.S_ISLNK(mode):
                try:
                    linkname = zf.read(info).decode("utf-8", "surrogateescape")
                except Exception:
                    fail(f"unreadable symlink entry in zip archive: {info.filename!r}")
                if (
                    not linkname
                    or "\x00" in linkname
                    or linkname.startswith(("/", "\\"))
                    or bad_target(extracted_name, linkname, True)
                ):
                    fail(f"unsafe symlink in zip archive: {info.filename!r} -> {linkname!r}")
                name_parts = [
                    p for p in extracted_name.replace("\\", "/").split("/") if p not in ("", ".")
                ]
                if extracted_name.endswith("/") or not name_parts or name_parts[-1] in (".", ".."):
                    fail(f"unsafe symlink name in zip archive: {info.filename!r}")
                key = "/".join(name_parts)
                # Reject symlinks whose path traverses another symlink.
                for i in range(1, len(name_parts)):
                    if "/".join(name_parts[:i]) in symlinks:
                        fail(f"unsafe symlink path in zip archive: {info.filename!r}")
                symlinks[key] = _link_parts(linkname)
            else:
                if mode and not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)):
                    fail(f"unsupported special file in zip archive: {info.filename!r}")
                members.append(extracted_name)
        # Validate every path against the complete link map so a later symlink
        # that changes an earlier link's meaning is still caught.
        for key, target_parts in symlinks.items():
            parent_key = key.rsplit("/", 1)[0] if "/" in key else ""
            parent = _resolve_path(parent_key, symlinks)
            if parent is None:
                fail(f"unsafe symlink parent in zip archive: {key!r}")
            if _resolve_parts(parent, target_parts, symlinks) is None:
                fail(f"symlink escapes archive root in zip archive: {key!r}")
            if _resolve_path(key, symlinks) is None:
                fail(f"symlink escapes archive root in zip archive: {key!r}")
        for extracted_name in members:
            if _resolve_path(extracted_name, symlinks) is None:
                fail(f"archive member escapes archive root in zip archive: {extracted_name!r}")
PYEOF
}

# Extract archive (tar.gz, tgz, zip)
extract_archive() {
    local archive_file="$1"
    local dest_dir="$2"
    local strip_components="${3:-0}"
    
    if [[ ! -f "$archive_file" ]]; then
        log_error "Archive file not found: $archive_file"
        return 1
    fi
    
    if ! [[ "$strip_components" =~ ^[0-9]+$ ]]; then
        log_error "strip_components must be a non-negative integer: $strip_components"
        return 1
    fi

    case "$archive_file" in
        *.tar.gz|*.tgz|*.zip)
            if ! _validate_archive_members "$archive_file" "$strip_components"; then
                log_error "Refusing to extract unsafe archive: $archive_file"
                return 1
            fi
            ;;
    esac

    log_info "Extracting archive: $archive_file"
    
    local extract_result=0
    
    case "$archive_file" in
        *.tar.gz|*.tgz)
            if [[ $strip_components -gt 0 ]]; then
                tar -xzf "$archive_file" -C "$dest_dir" --strip-components="$strip_components"
                extract_result=$?
            else
                tar -xzf "$archive_file" -C "$dest_dir"
                extract_result=$?
            fi
            ;;
        *.zip)
            # -o: overwrite existing files without an interactive prompt. Without it,
            # a reinstall/upgrade over a pre-existing dir stalls on a y/n prompt and
            # (non-interactively) defaults to "[N]one", silently keeping the STALE binary.
            unzip -o -q "$archive_file" -d "$dest_dir"
            extract_result=$?
            ;;
        *)
            log_error "Unsupported archive format: $archive_file"
            return 1
            ;;
    esac
    
    if [[ $extract_result -eq 0 ]]; then
        log_info "Archive extracted successfully"
        return 0
    else
        log_error "Failed to extract archive"
        return 1
    fi
}

# Download file with retry logic and security validation
download_file() {
    local url="$1"
    local output="$2"
    local max_retries="${3:-3}"
    
    # Use secure download function
    secure_download "$url" "$output" "$max_retries"
}


# Secure download function
secure_download() {
    local url="$1"
    local output="$2"
    local max_retries="${3:-3}"
    local retry_count=0
    local tmp_output

    if ! tmp_output="$(mktemp "${output}.tmp.XXXXXX" 2>/dev/null)"; then
        log_error "Failed to create temporary download file for $output"
        return 1
    fi

    while [[ $retry_count -lt $max_retries ]]; do
        if wget --timeout=30 --tries=1 -O "$tmp_output" "$url" 2>/dev/null; then
            if ! mv -f "$tmp_output" "$output"; then
                rm -f "$tmp_output" 2>/dev/null || true
                log_error "Failed to move downloaded file into place: $output"
                return 1
            fi
            log_info "Successfully downloaded: $output"
            return 0
        fi

        retry_count=$((retry_count + 1))
        if [[ $retry_count -lt $max_retries ]]; then
            log_warn "Download failed, attempt $retry_count/$max_retries"
            sleep 2
        fi
    done

    rm -f "$tmp_output" 2>/dev/null || true
    log_error "Failed to download $url after $max_retries attempts"
    return 1
}

# Verify a downloaded release asset against the release's checksums.txt.
# Usage: verify_asset_checksum <archive> <checksums_file> <asset_name>
# Accepts both "<hash>  <name>" and "<hash> *<name>" lines (binary marker).
verify_asset_checksum() {
    local archive="$1"
    local checksums_file="$2"
    local asset_name="${3:-$(basename "$archive")}"
    local expected actual

    if [[ ! -f "$archive" ]]; then
        log_error "Cannot verify checksum: archive not found: $archive"
        return 1
    fi
    if [[ ! -f "$checksums_file" ]]; then
        log_error "Cannot verify checksum: checksums file not found: $checksums_file"
        return 1
    fi

    expected="$(awk -v f="$asset_name" '$2 == f || $2 == "*" f {print $1; exit}' "$checksums_file")"
    if [[ ! "$expected" =~ ^[0-9a-fA-F]{64}$ ]]; then
        log_error "No valid checksum entry for $asset_name in $checksums_file"
        return 1
    fi

    actual="$(sha256sum "$archive" | awk '{print $1}')"
    if [[ "$actual" != "$expected" ]]; then
        log_error "Checksum mismatch for $asset_name (expected $expected, got $actual)"
        return 1
    fi

    log_info "Checksum verified for $asset_name"
    return 0
}

# Verify a downloaded release asset against an expected sha256 hex digest.
# Usage: verify_asset_sha256 <archive> <expected_sha256> [asset_name]
verify_asset_sha256() {
    local archive="$1"
    local expected="$2"
    local asset_name="${3:-$(basename "$archive")}"
    local actual

    if [[ ! -f "$archive" ]]; then
        log_error "Cannot verify checksum: archive not found: $archive"
        return 1
    fi
    if [[ ! "$expected" =~ ^[0-9a-fA-F]{64}$ ]]; then
        log_error "No valid sha256 digest for $asset_name"
        return 1
    fi

    actual="$(sha256sum "$archive" | awk '{print $1}')"
    if [[ "${actual,,}" != "${expected,,}" ]]; then
        log_error "Checksum mismatch for $asset_name (expected $expected, got $actual)"
        return 1
    fi

    log_info "Checksum verified for $asset_name"
    return 0
}

# Verify a downloaded release asset against the sha256 digest GitHub publishes
# for the release asset. Used for releases that do not publish a checksums.txt
# (Commit-Boost ships sigstore bundles instead).
# Usage: verify_github_release_asset_digest <archive> <repo> <asset_name>
verify_github_release_asset_digest() {
    local archive="$1"
    local repo="$2"
    local asset_name="${3:-$(basename "$archive")}"
    local release_json expected

    release_json="$(github_latest_release_json "$repo" || true)"
    if [[ -z "$release_json" ]]; then
        log_error "Cannot verify digest: failed to fetch GitHub release metadata for $repo"
        return 1
    fi

    expected="$(printf '%s\n' "$release_json" | python3 -c '
import json, sys
name = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for asset in data.get("assets", []):
    if asset.get("name") == name:
        digest = asset.get("digest") or ""
        if digest.startswith("sha256:"):
            print(digest.split(":", 1)[1])
        break
' "$asset_name" 2>/dev/null || true)"
    if [[ -z "$expected" ]]; then
        log_error "No sha256 digest for $asset_name in GitHub release metadata for $repo"
        return 1
    fi

    verify_asset_sha256 "$archive" "$expected" "$asset_name"
}

# =============================================================================
# SYSTEMD SERVICE FUNCTIONS
# =============================================================================

# Create systemd service
create_systemd_service() {
    local service_name="$1"
    local description="$2"
    local exec_start="$3"
    local user="${4:-$(whoami)}"
    local restart="${5:-on-failure}"
    local timeout_stop="${6:-600}"
    local restart_sec="${7:-5}"
    local timeout_sec="${8:-300}"
    local wants="${9:-network-online.target}"
    local after="${10:-network-online.target}"
    
    local service_file="$HOME/${service_name}.service"

    # CVE-2026-98432: keep Go clients (geth, prysm, mev-boost...) off MPTCP listeners.
    # Set in the unit itself so it holds even if the manager-wide default is missing.
    local env_line=""
    if [[ "${ENABLE_CVE_2026_98432_MITIGATION:-true}" == "true" ]]; then
        env_line='Environment="GODEBUG=multipathtcp=0"'
    fi
    
    cat > "$service_file" <<EOF
[Unit]
Description=$description
Wants=$wants
After=$after

[Service]
User=$user
${env_line}
ExecStart=$exec_start
Restart=$restart
TimeoutStopSec=$timeout_stop
RestartSec=$restart_sec
TimeoutSec=$timeout_sec

[Install]
WantedBy=multi-user.target
EOF

    sudo mv "$service_file" "/etc/systemd/system/${service_name}.service"
    sudo chmod 644 "/etc/systemd/system/${service_name}.service"
    log_info "Created systemd service: ${service_name}.service"
}

# Reload systemd manager configuration
daemon_reload_systemd() {
    if ! sudo systemctl daemon-reload; then
        if [[ "${CI_E2E:-}" == "true" ]]; then
            log_warn "CI E2E: systemctl unavailable (not in systemd), skipping daemon-reload"
            return 0
        fi
        log_error "Failed to reload systemd daemon"
        return 1
    fi
    return 0
}

# Check whether a service unit is registered in systemd
is_systemd_unit_registered() {
    local service_name="$1"
    local unit_name="${service_name%.service}.service"
    local listing names load_state

    # Fast path: query just this unit. A full list-unit-files scan costs
    # 1-2s on a live host and install/start scripts call this per service.
    load_state="$(systemctl show "$unit_name" -p LoadState --value 2>/dev/null || true)"
    case "$load_state" in
        loaded|masked|error|bad-setting|stub|merged) return 0 ;;
        not-found) return 1 ;;
    esac

    # Capture the listing before matching so a short-circuiting grep cannot close
    # the pipe early and SIGPIPE systemctl under set -o pipefail.
    listing="$(systemctl list-unit-files --type=service --no-legend 2>/dev/null || true)"
    [[ -n "$listing" ]] || return 1
    names="$(awk '{print $1}' <<< "$listing")"
    grep -Fxq "$unit_name" <<< "$names"
}

# Require a registered systemd unit
require_systemd_unit_registered() {
    local service_name="$1"
    if is_systemd_unit_registered "$service_name"; then
        return 0
    fi
    log_error "Required systemd unit is not registered: ${service_name%.service}.service"
    return 1
}

# Enable systemd service
enable_systemd_service() {
    local service_name="$1"
    
    if ! daemon_reload_systemd; then
        return 1
    fi
    if ! sudo systemctl enable "$service_name"; then
        return 1
    fi
    log_info "Enabled systemd service: $service_name"
}

# Enable and start systemd service
enable_and_start_systemd_service() {
    local service_name="$1"
    local start_timeout="${SYSTEMD_START_TIMEOUT_SEC:-120}"
    
    if ! enable_systemd_service "$service_name"; then
        return 1
    fi
    if ! sudo systemctl start "$service_name"; then
        log_error "Failed to start systemd service: $service_name"
        return 1
    fi
    if sudo systemctl is-active --quiet "$service_name"; then
        log_info "Started systemd service: $service_name"
    else
        # Services like cl/validator can take longer in CI while execution/beacon dependencies settle.
        local elapsed=0
        while [[ $elapsed -lt "$start_timeout" ]]; do
            sleep 2
            elapsed=$((elapsed + 2))
            if sudo systemctl is-active --quiet "$service_name"; then
                log_info "Started systemd service: $service_name"
                return 0
            fi
        done
        log_error "Failed to start systemd service: $service_name (waited ${start_timeout}s)"
        log_error "systemctl status ${service_name}:"
        sudo systemctl status "$service_name" --no-pager -l 2>/dev/null | sed 's/^/  /' || true
        log_error "Recent journalctl for ${service_name}:"
        sudo journalctl -u "$service_name" -n 80 --no-pager 2>/dev/null | sed 's/^/  /' || true
        return 1
    fi
}

# Wait for Engine API port to be listening (eth1.service active != Engine API ready)
# Java clients (Besu, Teku) and Erigon can take 30-90s to open 8551 after process start
# Usage: wait_for_engine_api [timeout_seconds]
# Returns 0 when port is listening, 1 on timeout
wait_for_engine_api() {
    local timeout="${1:-90}"
    local port="${ENGINE_PORT:-8551}"
    local host="${LH:-127.0.0.1}"
    local elapsed=0
    while [[ $elapsed -lt $timeout ]]; do
        if _check_tcp_port_listening "$host" "$port"; then
            log_info "Engine API listening on ${host}:${port} (after ${elapsed}s)"
            return 0
        fi
        sleep 2
        elapsed=$((elapsed + 2))
    done
    log_error "Engine API ${host}:${port} not listening after ${timeout}s (eth1 may still be initializing)"
    log_error "Diagnostics: eth1 status=$(sudo systemctl is-active eth1 2>/dev/null || echo 'unknown')"
    log_error "Listening ports (ss -tln):"
    ss -tln 2>/dev/null | sed 's/^/  /' || true
    log_error "eth1 journal (last 30 lines):"
    sudo journalctl -u eth1 -n 30 --no-pager 2>/dev/null | sed 's/^/  /' || true
    return 1
}

# Check whether a local TCP endpoint is accepting connections.
# Uses ss when available; falls back to bash /dev/tcp probe for minimal images.
_check_tcp_port_listening() {
    local host="$1"
    local port="$2"
    local ss_listing=""
    if [[ ! "$port" =~ ^[0-9]+$ ]] || (( port < 1 || port > 65535 )); then
        return 1
    fi
    if [[ ! "$host" =~ ^[][A-Za-z0-9._:-]+$ ]]; then
        return 1
    fi
    if command -v ss >/dev/null 2>&1; then
        ss_listing="$(ss -tln 2>/dev/null || true)"
        if grep -qE "[[:space:]]${host}:${port}[[:space:]]" <<< "$ss_listing"; then
            return 0
        fi
        if [[ "$host" == "127.0.0.1" || "$host" == "localhost" ]]; then
            if grep -qE ":${port}[[:space:]]" <<< "$ss_listing"; then
                return 0
            fi
        fi
    fi

    timeout 1 bash -c ":</dev/tcp/\$1/\$2" _ "$host" "$port" >/dev/null 2>&1
}

# =============================================================================
# SYSTEM MANAGEMENT FUNCTIONS
# =============================================================================

# Canonical service names used across install/update/maintenance scripts.
ETH_CORE_SERVICES=("eth1" "cl" "validator")
ETH_MEV_SERVICES=("mev" "commit-boost-pbs" "commit-boost-signer" "ethgas")
ETH_WEB_SERVICES=("nginx" "caddy")
ETH_ALL_SERVICES=("${ETH_CORE_SERVICES[@]}" "${ETH_MEV_SERVICES[@]}" "${ETH_WEB_SERVICES[@]}")

service_exists() {
    local service="$1"
    local unit_name="${service%.service}.service"
    local unit_files load_state

    # Fast path: ask systemd about this one unit instead of scanning every unit
    # file. start/stop/restart call service_exists in loops, and a full listing
    # costs 1-2s per call on a live host.
    load_state="$(systemctl show "$unit_name" -p LoadState --value 2>/dev/null || true)"
    case "$load_state" in
        loaded|masked|error|bad-setting|stub|merged) return 0 ;;
        not-found) return 1 ;;
    esac

    # Fallback for stubs/non-systemd hosts: capture the listing before matching
    # so pipefail + grep -q cannot SIGPIPE systemctl and hide an installed unit.
    unit_files="$(systemctl list-unit-files 2>/dev/null || true)"
    [[ -n "$unit_files" ]] || return 1
    grep -q "^${unit_name//./\\.}" <<< "$unit_files"
}

service_enabled() {
    local service="$1"
    systemctl is-enabled --quiet "$service" 2>/dev/null
}

service_active() {
    local service="$1"
    systemctl is-active --quiet "$service" 2>/dev/null
}

show_service_status() {
    log_info "Service status summary:"
    local service status
    local -A statuses=()
    if declare -F check_service_statuses >/dev/null 2>&1; then
        while IFS='=' read -r service status; do
            if [[ -n "$service" && -n "$status" ]]; then
                statuses["$service"]="$status"
            fi
        done < <(check_service_statuses "${ETH_ALL_SERVICES[@]}")
    fi
    for service in "${ETH_ALL_SERVICES[@]}"; do
        if [[ -n "${statuses[$service]:-}" ]]; then
            status="${statuses[$service]}"
        else
            status=$(check_service_status "$service")
        fi
        case "$status" in
            running)   echo "  - $service: running" ;;
            stopped)   echo "  - $service: stopped (enabled)" ;;
            disabled)  echo "  - $service: disabled" ;;
            *)         echo "  - $service: not installed" ;;
        esac
    done
}

start_service_if_installed() {
    local service="$1"
    if service_exists "$service"; then
        log_info "Starting $service..."
        sudo systemctl start "$service" || log_warn "Failed to start $service"
    fi
}

restart_service_if_installed() {
    local service="$1"
    if service_exists "$service"; then
        log_info "Restarting $service..."
        sudo systemctl restart "$service" || log_warn "Failed to restart $service"
    fi
}

stop_service_if_active() {
    local service="$1"
    if service_active "$service"; then
        log_info "Stopping $service..."
        sudo systemctl stop "$service" || log_warn "Failed to stop $service"
    fi
}

choose_mev_stack() {
    # Commit-Boost stack takes precedence when installed/enabled as it replaces mev.
    if service_exists "commit-boost-pbs" && service_enabled "commit-boost-pbs"; then
        local stack=("commit-boost-pbs")
        if service_exists "commit-boost-signer" && service_enabled "commit-boost-signer"; then
            stack+=("commit-boost-signer")
        fi
        if service_exists "ethgas" && service_enabled "ethgas"; then
            stack+=("ethgas")
        fi
        echo "${stack[*]}"
        return 0
    fi

    if service_exists "mev" && service_enabled "mev"; then
        echo "mev"
        return 0
    fi

    echo ""
}

start_all_services() {
    log_info "Starting Ethereum services..."
    local service

    for service in "${ETH_CORE_SERVICES[@]}"; do
        start_service_if_installed "$service"
    done

    local mev_stack
    mev_stack=$(choose_mev_stack)
    if [[ -n "$mev_stack" ]]; then
        for service in $mev_stack; do
            start_service_if_installed "$service"
        done
    fi

    for service in "${ETH_WEB_SERVICES[@]}"; do
        if service_exists "$service" && service_enabled "$service"; then
            start_service_if_installed "$service"
        fi
    done

    log_info "Service start sequence complete"
}

restart_all_services() {
    log_info "Restarting Ethereum services..."
    local service

    for service in "${ETH_CORE_SERVICES[@]}"; do
        restart_service_if_installed "$service"
    done

    local mev_stack
    mev_stack=$(choose_mev_stack)
    if [[ -n "$mev_stack" ]]; then
        for service in $mev_stack; do
            restart_service_if_installed "$service"
        done
    fi

    for service in "${ETH_WEB_SERVICES[@]}"; do
        if service_exists "$service"; then
            restart_service_if_installed "$service"
        fi
    done

    log_info "Service restart sequence complete"
}

# Stop all Ethereum services
stop_all_services() {
    log_info "Stopping all Ethereum services..."

    local service
    for service in "${ETH_ALL_SERVICES[@]}"; do
        if service_exists "$service"; then
            stop_service_if_active "$service"
        fi
    done

    log_info "All services stopped"
}

add_ppa_repository() {
    local ppa="$1"
    
    if ! command_exists add-apt-repository; then
        sudo env DEBIAN_FRONTEND=noninteractive apt-get update
        sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y software-properties-common
    fi
    
    sudo add-apt-repository -y "$ppa"
    sudo env DEBIAN_FRONTEND=noninteractive apt-get update
    log_info "Added PPA repository: $ppa"
}

# Install dependencies
# Uses --no-install-recommends to avoid pulling in postfix (cron suggests mail-transport-agent)
# Ethereum nodes do not need a mail server or local mailbox
install_dependencies() {
    local packages=("$@")
    
    log_info "Installing dependencies: ${packages[*]}"
    
    sudo apt-get update
    if sudo apt-get install -y --no-install-recommends "${packages[@]}"; then
        log_info "Dependencies installed successfully"
    else
        log_error "Failed to install some dependencies"
        return 1
    fi
}

# Setup firewall rules
# When CI_E2E=true (Docker E2E test): skip UFW - container lacks kernel modules for iptables/nftables
setup_firewall_rules() {
    local ports=("$@")
    log_info "Setting up firewall rules for ports: ${ports[*]}"
    if [[ "${CI_E2E:-}" == "true" ]]; then
        log_warn "CI E2E: skipping UFW (container lacks kernel modules)"
        return 0
    fi
    # Install UFW if not present
    if ! command_exists ufw; then
        sudo apt-get update
        sudo apt-get install -y ufw
    fi
    
    # Enable UFW if not already enabled
    if ! sudo ufw status | grep -q "Status: active"; then
        sudo ufw --force enable
    fi
    
    # Add rules for each port
    for port in "${ports[@]}"; do
        sudo ufw allow "$port"
        log_info "Added firewall rule for port $port"
    done
}

# Run install script (used by run_2.sh flag mode)
# Uses global _run_install_log_file so RETURN trap can reference it (local vars out of scope at trap time)
run_install_script() {
    local script="$1"
    local name="${2:-$(basename "$script" .sh)}"
    local exit_code
    if [[ ! -f "$script" ]]; then
        log_error "Script not found: $script"
        return 1
    fi
    log_info "Installing $name..."
    _run_install_log_file=$(mktemp)
    trap 'rm -f "$_run_install_log_file"' RETURN
    set +e
    "$script" 2>&1 | tee "$_run_install_log_file"
    exit_code=$?
    set -e
    if [[ $exit_code -eq 0 ]]; then
        log_info "✓ $name installed"
        return 0
    else
        log_error "Failed to install $name (exit=$exit_code)"
        log_error "Last 15 lines of output:"
        tail -15 "$_run_install_log_file" | while IFS= read -r line; do log_error "  $line"; done
        return 1
    fi
}

# Ensure JWT secret exists and is not group/world accessible
ensure_jwt_secret() {
    local jwt_path="$1"
    local jwt_dir

    jwt_dir="$(dirname "$jwt_path")"

    if [[ -L "$jwt_path" ]]; then
        log_error "Refusing to use a symlink as JWT secret: $jwt_path"
        return 1
    fi
    if [[ -e "$jwt_path" && ! -f "$jwt_path" ]]; then
        log_error "Refusing to use a non-regular file as JWT secret: $jwt_path"
        return 1
    fi

    mkdir -p "$jwt_dir"
    if ! chmod 700 "$jwt_dir"; then
        log_error "Failed to set permissions on JWT secret directory: $jwt_dir"
        return 1
    fi

    if [[ ! -s "$jwt_path" ]]; then
        if [[ -f "$jwt_path" ]]; then
            log_warn "Existing JWT secret is empty; generating a new secret at $jwt_path"
        fi
        log_info "Generating JWT secret at $jwt_path"
        if ! (umask 077 && openssl rand -hex 32 > "$jwt_path"); then
            log_error "Failed to generate JWT secret at $jwt_path"
            return 1
        fi
        log_info "JWT secret generated and secured"
    else
        local jwt_value
        local xtrace_was_on=false
        case $- in *x*) xtrace_was_on=true ;; esac
        # A traced run (bash -x) would print the secret.
        { set +x; } 2>/dev/null
        jwt_value="$(tr -d '\r\n' < "$jwt_path" 2>/dev/null || true)"
        # Prysm's generate-auth-secret and geth both write the secret with a 0x
        # prefix (hexutil.Encode); every client accepts it, so allow it here.
        if [[ ! "$jwt_value" =~ ^(0x)?[0-9a-fA-F]{64}$ ]]; then
            unset jwt_value
            if [[ "$xtrace_was_on" == true ]]; then set -x; fi
            log_error "Refusing to use malformed JWT secret at $jwt_path (expected 64 hex characters, optional 0x prefix)"
            return 1
        fi
        unset jwt_value
        if [[ "$xtrace_was_on" == true ]]; then set -x; fi
        log_info "JWT secret already exists at $jwt_path"
    fi

    if ! chmod 600 "$jwt_path"; then
        log_error "Failed to set permissions on JWT secret: $jwt_path"
        return 1
    fi
}

# Ensure a systemd EnvironmentFile holds a single secret variable.
# Generates a random 32-byte hex secret on first run and reuses it afterwards,
# so reruns are idempotent. The secret value is never logged or echoed; only
# the variable name and file path appear in output.
ensure_secret_env_var() {
    local env_file="$1"
    local var_name="$2"
    local env_dir

    env_dir="$(dirname "$env_file")"

    if [[ -L "$env_file" ]]; then
        log_error "Refusing to use a symlink as secret file: $env_file"
        return 1
    fi
    if [[ -e "$env_file" && ! -f "$env_file" ]]; then
        log_error "Refusing to use a non-regular file as secret file: $env_file"
        return 1
    fi

    mkdir -p "$env_dir"
    if ! chmod 700 "$env_dir"; then
        log_error "Failed to set permissions on secret directory: $env_dir"
        return 1
    fi

    if [[ ! -s "$env_file" ]] || ! grep -Eq "^${var_name}=.+" "$env_file"; then
        local secret
        local xtrace_was_on=false
        case $- in *x*) xtrace_was_on=true ;; esac
        # A traced run (bash -x) would print the generated secret.
        { set +x; } 2>/dev/null
        secret="$(openssl rand -hex 32)"
        if ! (umask 077 && printf '%s=%s\n' "$var_name" "$secret" > "$env_file"); then
            unset secret
            if [[ "$xtrace_was_on" == true ]]; then set -x; fi
            log_error "Failed to write $var_name to $env_file"
            return 1
        fi
        unset secret
        if [[ "$xtrace_was_on" == true ]]; then set -x; fi
        log_info "Generated $var_name at $env_file"
    else
        log_info "$var_name already configured at $env_file"
    fi

    if ! chmod 600 "$env_file"; then
        log_error "Failed to set permissions on secret file: $env_file"
        return 1
    fi
}

# =============================================================================
# INPUT VALIDATION FUNCTIONS
# =============================================================================

# Validate menu choice
validate_menu_choice() {
    local choice="$1"
    local max="${2:-10}"
    
    # Check if choice is a number
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        return 1
    fi
    
    # Check if choice is within valid range
    if [[ $choice -lt 1 ]] || [[ $choice -gt $max ]]; then
        return 1
    fi
    
    return 0
}

# =============================================================================
# SYSTEM VALIDATION FUNCTIONS
# =============================================================================

# Check system requirements (min_memory_gb, min_disk_gb)
# Logs warnings if below threshold but never fails - allows CI/Docker E2E to proceed.
# Real servers will see the warning; clients may fail at runtime if undersized.
check_system_requirements() {
    local min_memory_gb="${1:-16}"
    local min_disk_gb="${2:-1000}"
    log_info "Checking system requirements (${min_memory_gb}GB RAM, ${min_disk_gb}GB disk recommended)..."
    local ok=true
    local total_memory_gb
    total_memory_gb=$(free -g 2>/dev/null | awk 'NR==2{print $2}' || echo "0")
    if [[ "${total_memory_gb:-0}" -lt "$min_memory_gb" ]] 2>/dev/null; then
        log_warn "⚠ Low memory: ${total_memory_gb:-?}GB available, ${min_memory_gb}GB recommended (proceeding anyway)"
        ok=false
    fi
    local available_disk_gb
    available_disk_gb=$(df -BG / 2>/dev/null | awk 'NR==2{print $4}' | sed 's/G//' || echo "0")
    if [[ "${available_disk_gb:-0}" -lt "$min_disk_gb" ]] 2>/dev/null; then
        log_warn "⚠ Low disk: ${available_disk_gb:-?}GB available, ${min_disk_gb}GB recommended (proceeding anyway)"
        ok=false
    fi
    if [[ "$ok" == "true" ]]; then
        log_info "✓ System requirements check passed"
    fi
    return 0
}

# Check system compatibility
check_system_compatibility() {
    log_info "Checking system compatibility..."
    
    # Check OS
    if [[ -f /etc/os-release ]]; then
        local os_id
        os_id=$(grep "^ID=" /etc/os-release | cut -d'=' -f2 | tr -d '"')
        case "$os_id" in
            "ubuntu"|"debian")
                log_info "✓ Running on $os_id"
                ;;
            *)
                log_warn "⚠ Unsupported OS: $os_id (designed for Ubuntu/Debian)"
                ;;
        esac
    fi
    
    # Check architecture
    local arch
    arch=$(uname -m)
    if [[ "$arch" != "x86_64" ]]; then
        log_error "Unsupported architecture: $arch (requires x86_64)"
        return 1
    fi
    
    log_info "✓ System compatibility check passed"
    return 0
}

# Root check standardization
require_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "This script must be run as root"
        exit 1
    fi
}

# Require root or sudo - re-exec with sudo if not root
# Use for scripts that need root but should work when run as: sudo ./script.sh or ./script.sh (re-execs)
require_sudo_or_root() {
    if [[ $EUID -ne 0 ]]; then
        if ! command -v sudo >/dev/null 2>&1; then
            log_error "This script requires root privileges. Run as root or install sudo."
            exit 1
        fi
        log_info "Re-executing with sudo to obtain root privileges..."
        exec sudo "$0" "$@"
    fi
}

# Helper: add keys from a file to merged_file, track count and sources
_collect_keys_from() {
    local src_file="$1"
    local source_name="$2"
    local merged_file="$3"
    local -n _count=$4
    local -n _sources=$5
    if [[ -f "$src_file" ]] && [[ -s "$src_file" ]]; then
        while IFS= read -r key; do
            [[ -z "$key" || "$key" =~ ^# ]] && continue
            if ! grep -Fqx "$key" "$merged_file" 2>/dev/null; then
                echo "$key" >> "$merged_file"
                _count=$((_count + 1))
            fi
        done < "$src_file"
        _sources+=("$source_name")
    fi
}

# Collect authorized_keys only from root and SUDO_USER (the operator invoking sudo).
# Never merge keys from arbitrary local /home/* accounts into the operator key file.
# Returns path to merged keys file; also creates backup in /root/authorized_keys_backup_*.txt
# Caller must be root (via require_sudo_or_root)
collect_and_backup_authorized_keys() {
    local merged_file
    merged_file="$(mktemp)"
    local key_count=0
    local sources=()

    # 1. Root
    _collect_keys_from /root/.ssh/authorized_keys "root" "$merged_file" key_count sources

    # 2. SUDO_USER (original invoker when run via sudo) - use getent for home (supports /var/lib/jenkins etc)
    if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
        local sudo_home
        sudo_home=$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || true)
        [[ -z "$sudo_home" ]] && sudo_home="/home/$SUDO_USER"
        _collect_keys_from "$sudo_home/.ssh/authorized_keys" "$SUDO_USER" "$merged_file" key_count sources
    fi

    # Strategy 2 (PR 90): CI fallback - when no keys and in CI, create test keys and retry root
    if [[ $key_count -eq 0 ]] && { [[ "${CI:-}" == "true" ]] || [[ "${GITHUB_ACTIONS:-}" == "true" ]]; }; then
        mkdir -p /root/.ssh
        printf '%s\n' "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI test-key-for-e2e" > /root/.ssh/authorized_keys
        chmod 600 /root/.ssh/authorized_keys
        if [[ -f /root/.ssh/authorized_keys ]] && [[ -s /root/.ssh/authorized_keys ]]; then
            _collect_keys_from /root/.ssh/authorized_keys "root(ci-fallback)" "$merged_file" key_count sources
        fi
    fi

    if [[ $key_count -eq 0 ]]; then
        rm -f "$merged_file"
        echo ""
        return 1
    fi

    # Backup merged keys to /root for recovery
    local backup_dir="/root"
    local backup_file
    backup_file="$backup_dir/authorized_keys_backup_$(date +%Y%m%d_%H%M%S).txt"
    cp "$merged_file" "$backup_file"
    chmod 600 "$backup_file"
    log_info "Backed up authorized_keys to $backup_file (from: ${sources[*]})" >&2

    echo "$merged_file"
    return 0
}

# =============================================================================
# SECURITY FUNCTIONS - Required for run_1.sh and run_2.sh
# =============================================================================

# Secure user creation and setup
# Migrates SSH authorized_keys to the new user (from provided file or root)
# When ssh_key_file is provided and has content, uses it (already contains root + SUDO_USER keys)
# Otherwise falls back to root's authorized_keys for backward compatibility
setup_secure_user() {
    local username="$1"
    local password="$2"
    local ssh_key_file="${3:-}"

    if [[ ! "$username" =~ ^[A-Za-z_][A-Za-z0-9_-]{0,31}$ ]]; then
        log_error "Invalid username: $username (expected letters, digits, underscore, hyphen)"
        return 1
    fi

    log_info "Setting up secure user: $username"

    # Create user if it doesn't exist
    if ! id -u "$username" >/dev/null 2>&1; then
        log_info "Creating user: $username"
        if ! useradd -m -d "/home/$username" -s /bin/bash "$username"; then
            log_error "Failed to create user: $username"
            return 1
        fi
    else
        log_info "User $username already exists"
    fi

    # Set password
    if [[ -n "$password" ]]; then
        log_info "Setting password for user: $username"
        if ! echo "$username:$password" | chpasswd; then
            log_error "Failed to set password for user: $username"
            return 1
        fi
    fi

    # Setup SSH directory
    local ssh_dir="/home/$username/.ssh"
    mkdir -p "$ssh_dir"

    # Use provided merged keys file (from collect_and_backup_authorized_keys) if it has content
    local used_provided_keys=0
    if [[ -n "$ssh_key_file" && -f "$ssh_key_file" ]] && [[ -s "$ssh_key_file" ]]; then
        cp "$ssh_key_file" "$ssh_dir/authorized_keys"
        log_info "SSH keys copied from collected/backed-up file for user: $username"
        used_provided_keys=1
    fi

    # Fallback: migrate root's SSH authorized_keys when no merged file was provided
    # This prevents lockout when PermitRootLogin is later restricted
    if [[ $used_provided_keys -eq 0 ]]; then
        if [[ -f /root/.ssh/authorized_keys ]] && [[ -s /root/.ssh/authorized_keys ]]; then
            if [[ -f "$ssh_dir/authorized_keys" ]]; then
                while IFS= read -r key; do
                    [[ -z "$key" || "$key" =~ ^# ]] && continue
                    if ! grep -Fqx "$key" "$ssh_dir/authorized_keys" 2>/dev/null; then
                        echo "$key" >> "$ssh_dir/authorized_keys"
                    fi
                done < /root/.ssh/authorized_keys
            else
                cp /root/.ssh/authorized_keys "$ssh_dir/authorized_keys"
            fi
            log_info "Root SSH authorized_keys migrated to user: $username"
        else
            log_warn "No root SSH keys found to migrate to $username"
            log_warn "Ensure you can authenticate as $username before restricting root access"
        fi
    fi

    # Set correct ownership and permissions
    chown -R "$username:$username" "$ssh_dir"
    chmod 700 "$ssh_dir"
    if [[ -f "$ssh_dir/authorized_keys" ]]; then
        chmod 600 "$ssh_dir/authorized_keys"
    fi

    # Configure sudo access (NOPASSWD for staking operations)
    log_info "Configuring sudo for user: $username"
    usermod -aG sudo "$username"

    cat > "/etc/sudoers.d/$username" << EOF
$username ALL=(ALL) NOPASSWD:ALL
EOF

    chmod 440 "/etc/sudoers.d/$username"

    if visudo -cf "/etc/sudoers.d/$username" >/dev/null 2>&1; then
        log_info "Sudo configured for user: $username"
    else
        log_error "Invalid sudoers syntax for $username, removing file"
        rm -f "/etc/sudoers.d/$username"
        return 1
    fi

    log_info "User $username setup complete"
}

# Detect the correct SSH service name (ssh on Ubuntu 22.04+, sshd on older/other distros)
get_ssh_service_name() {
    local unit_files
    unit_files="$(systemctl list-unit-files ssh.service 2>/dev/null || true)"
    if [[ -n "$unit_files" ]] && grep -Fq "ssh.service" <<< "$unit_files"; then
        echo "ssh"
    else
        echo "sshd"
    fi
}

# Configure SSH with security hardening
# Uses the hardened configs/sshd_config template with port substitution
configure_ssh() {
    local ssh_port="$1"
    local project_root="${2:-}"

    if ! is_valid_port "$ssh_port"; then
        log_error "Invalid SSH port: $ssh_port (must be 1-65535)"
        return 1
    fi

    log_info "Configuring SSH security hardening on port $ssh_port..."

    # Resolve project root if not passed
    if [[ -z "$project_root" ]]; then
        project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    fi

    local config_template="$project_root/configs/sshd_config"
    local banner_file="$project_root/configs/ssh_banner"

    # Validate template exists
    if [[ ! -f "$config_template" ]]; then
        log_error "SSH config template not found: $config_template"
        return 1
    fi

    # Backup original SSH config (only if no backup exists yet)
    if [[ ! -f /etc/ssh/sshd_config.backup ]]; then
        cp /etc/ssh/sshd_config /etc/ssh/sshd_config.backup
        log_info "Original SSH config backed up to /etc/ssh/sshd_config.backup"
    fi

    # Deploy the hardened config template with port substitution
    cp "$config_template" /etc/ssh/sshd_config
    sed -i "s/^Port .*/Port $ssh_port/" /etc/ssh/sshd_config

    # Audit sshd_config.d drop-in directory. The hardened template deliberately
    # does not include it: first-match semantics and Match blocks in drop-ins can
    # otherwise re-enable password or root authentication.
    if [[ -d /etc/ssh/sshd_config.d ]]; then
        local dropin_count
        dropin_count=$(find /etc/ssh/sshd_config.d -name "*.conf" -type f 2>/dev/null | wc -l)
        if [[ "$dropin_count" -gt 0 ]]; then
            log_warn "Found $dropin_count drop-in config(s) in /etc/ssh/sshd_config.d/ that may override hardened settings"
            find /etc/ssh/sshd_config.d -name "*.conf" -type f -exec basename {} \; 2>/dev/null | while read -r f; do
                log_warn "  Drop-in: $f"
            done
        fi
    fi

    # CRITICAL: During Phase 1, allow BOTH root (key-only) and the new user
    # This prevents lockout. Root access can be removed later in Phase 2
    # after verifying the new user can log in successfully.
    # PermitRootLogin is already "prohibit-password" in the template (key-only).
    # Do NOT add AllowUsers here — it would lock out root before key migration.

    # Deploy SSH banner
    if [[ -f "$banner_file" ]]; then
        cp "$banner_file" /etc/ssh/ssh_banner
        log_info "SSH banner deployed"
    else
        log_warn "SSH banner file not found: $banner_file"
    fi

    # Set secure permissions
    chmod 600 /etc/ssh/sshd_config

    # Validate the new config before applying
    if ! sshd -t 2>/dev/null; then
        log_error "SSH config validation failed! Restoring backup."
        cp /etc/ssh/sshd_config.backup /etc/ssh/sshd_config
        return 1
    fi
    log_info "SSH config validation passed"

    # Detect correct service name and reload (not restart, to preserve active sessions)
    local ssh_service
    ssh_service=$(get_ssh_service_name)

    if systemctl reload "$ssh_service" 2>/dev/null; then
        log_info "SSH service reloaded successfully ($ssh_service)"
    elif systemctl restart "$ssh_service" 2>/dev/null; then
        log_warn "SSH reload failed, restarted $ssh_service instead"
    else
        log_error "Failed to reload/restart SSH service ($ssh_service)"
        return 1
    fi

    if systemctl is-active --quiet "$ssh_service"; then
        log_info "SSH configured and running on port $ssh_port"
    else
        log_error "SSH service is not running after configuration!"
        log_error "Restoring backup config..."
        cp /etc/ssh/sshd_config.backup /etc/ssh/sshd_config
        systemctl restart "$ssh_service" 2>/dev/null
        return 1
    fi
}


# Generate, display, and save secure handoff information
# Also saves to /root/handoff_info.txt with restricted permissions
generate_handoff_info() {
    local username="$1"
    local password="$2"
    local server_ip="${3:-}"
    local ssh_port="${4:-22}"

    # Auto-detect server IP if not provided
    if [[ -z "$server_ip" ]]; then
        server_ip=$(detect_external_ip || true)
        [[ -n "$server_ip" ]] || server_ip="YOUR_SERVER_IP"
    fi

    local ssh_cmd="ssh $username@$server_ip"
    if [[ "$ssh_port" != "22" ]]; then
        ssh_cmd="ssh -p $ssh_port $username@$server_ip"
    fi

    log_info "Generating secure handoff information..."

    # run_1.sh copies repo to ~/eth2-quickstart; run_2.sh is always present
    local next_step="cd ~/eth2-quickstart && ./run_2.sh"

    local auth_line="Authentication: SSH key only (no password)"
    [[ -n "$password" ]] && auth_line="Password: $password (sudo/console fallback)"

    local handoff_text
    handoff_text=$(cat << EOF
=== SECURE HANDOFF INFORMATION ===
Username: $username
$auth_line
Server IP: $server_ip
SSH Port: $ssh_port
SSH Command: $ssh_cmd

Next Step (after reboot, SSH as $username):
  $next_step

IMPORTANT: SSH key authentication is required.
Authorized keys (root + sudo user) have been migrated to this user.
Delete /root/handoff_info.txt after noting this information.

AIDE: After apt upgrade, update the integrity database:
  sudo aide --config=/etc/aide/aide.conf --update
  sudo mv /var/lib/aide/aide.db.new /var/lib/aide/aide.db

Generated: $(date)
=====================================
EOF
)

    # Display to console
    echo ""
    echo "$handoff_text"
    echo ""

    # Save to file with restricted permissions
    echo "$handoff_text" > /root/handoff_info.txt
    chmod 600 /root/handoff_info.txt

    log_info "After reboot: $ssh_cmd"
    log_info "Then run: $next_step"
}


apply_network_security() {
    log_info "Applying OS and network hardening..."

    # Restrict shared memory (takes effect after reboot via fstab)
    append_once /etc/fstab $'tmpfs\t/run/shm\ttmpfs\tro,noexec,nosuid\t0 0'

    # Disable unnecessary network services
    systemctl disable bluetooth 2>/dev/null || true
    systemctl disable cups 2>/dev/null || true
    systemctl disable avahi-daemon 2>/dev/null || true

    # Configure kernel parameters for security using a drop-in file
    # Using /etc/sysctl.d/ avoids duplication issues with appending to sysctl.conf
    local sysctl_file="/etc/sysctl.d/99-eth2-hardening.conf"
    cat > "$sysctl_file" << 'EOF'
# Network security settings - eth2-quickstart hardening
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.secure_redirects = 0
net.ipv4.conf.default.secure_redirects = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.icmp_ignore_bogus_error_responses = 1
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
EOF
    # CVE-2026-98432: the known exploit needs an MPTCP listener (per-namespace sysctl)
    if [[ "${ENABLE_CVE_2026_98432_MITIGATION:-true}" == "true" ]]; then
        echo "net.mptcp.enabled = 0" >> "$sysctl_file"
    fi

    # Apply sysctl settings
    sysctl --system >/dev/null 2>&1 || true

    # CVE-2026-98432: nft IPv4-options drop + GODEBUG=multipathtcp=0 (no-op when opted out)
    "$(dirname "${BASH_SOURCE[0]}")/../install/security/cve_2026_98432_mitigation.sh"

    log_info "Network security applied"
}

setup_security_monitoring() {
    log_info "Setting up security monitoring..."

    # Create security monitoring script
    tee /usr/local/bin/security_monitor.sh > /dev/null << 'EOF'
#!/bin/bash
# Security monitoring script

LOG_FILE="/var/log/security_monitor.log"
DATE=$(date '+%Y-%m-%d %H:%M:%S')

echo "[$DATE] Security monitoring check" >> "$LOG_FILE"

# Check for failed login attempts
if command -v lastb >/dev/null 2>&1; then
    failed_logins=$(lastb | wc -l)
    if [[ $failed_logins -gt 0 ]]; then
        echo "[$DATE] WARNING: $failed_logins failed login attempts detected" >> "$LOG_FILE"
    fi
fi

# Check for suspicious processes
if pgrep -f "nc -l" >/dev/null 2>&1; then
    echo "[$DATE] WARNING: Suspicious netcat listener detected" >> "$LOG_FILE"
fi

# Check disk usage
disk_usage=$(df / | awk 'NR==2{print $5}' | sed 's/%//')
if [[ $disk_usage -gt 90 ]]; then
    echo "[$DATE] WARNING: Disk usage at ${disk_usage}%" >> "$LOG_FILE"
fi

echo "[$DATE] Security monitoring check complete" >> "$LOG_FILE"
EOF

    chmod +x /usr/local/bin/security_monitor.sh

    # Add to crontab (idempotent — only adds if not already present)
    # crontab -l exits 1 when no crontab exists; capture with || true to avoid pipefail exit
    local cron_entry="*/15 * * * * /usr/local/bin/security_monitor.sh"
    local existing_crontab
    existing_crontab=$(crontab -l 2>/dev/null) || true
    if ! echo "$existing_crontab" | grep -Fq "/usr/local/bin/security_monitor.sh"; then
        (echo "$existing_crontab"; echo "$cron_entry") | crontab -
    fi

    # Setup log rotation for security monitor
    tee /etc/logrotate.d/security_monitor > /dev/null << 'LOGROTATE'
/var/log/security_monitor.log {
    weekly
    rotate 4
    compress
    delaycompress
    missingok
    notifempty
}
LOGROTATE

    log_info "Security monitoring setup complete"
}


# validate_user_input remains — used by install scripts for interactive input
validate_user_input() {
    local input="$1"
    local max_length="${2:-50}"
    local min_length="${3:-1}"
    local pattern=""

    # Support the legacy (input, pattern, max_length) form still used by
    # select_clients.sh as well as the (input, max_length, min_length) form.
    # A non-numeric second argument is treated as a pattern.
    if [[ -n "$max_length" && ! "$max_length" =~ ^[0-9]+$ ]]; then
        pattern="$max_length"
        max_length="${3:-255}"
        min_length=1
    fi

    # Handle empty parameters
    if [[ -z "$max_length" ]]; then
        max_length=50
    fi
    if [[ -z "$min_length" ]]; then
        min_length=1
    fi

    # Check length
    if [[ ${#input} -lt $min_length ]] || [[ ${#input} -gt $max_length ]]; then
        return 1
    fi

    # Check pattern when one was supplied
    if [[ -n "$pattern" && ! "$input" =~ $pattern ]]; then
        return 1
    fi

    # Check for dangerous characters using grep
    if echo "$input" | grep -q '[<>"'\'';&|`$]'; then
        return 1
    fi

    return 0
}

# =============================================================================
# REFACTORING FUNCTIONS - Requested in REFACTORING_AUDIT_REPORT.md
# =============================================================================

# 2. Installation Start Messages - log_installation_start()
log_installation_start() {
    local client_name="$1"
    log_info "Starting $client_name installation..."
}

# 3. Installation Complete Messages - log_installation_complete()
log_installation_complete() {
    local client_name="$1"
    local service_name="$2"
    
    log_info "$client_name installation completed!"
    log_info "To check status: sudo systemctl status $service_name"
    log_info "To start service: sudo systemctl start $service_name"
    log_info "To enable service: sudo systemctl enable $service_name"
    log_info "To view logs: sudo journalctl -u $service_name -f"
}

# 4. Setup Information Display - display_client_setup_info()
display_client_setup_info() {
    local client_name="$1"
    local beacon_service="${2:-}"
    local validator_service="${3:-}"
    local beacon_desc="${4:-Beacon Node}"
    local validator_desc="${5:-Validator Client}"
    
    cat << EOF

=== $client_name Setup Information ===
$client_name has been installed with the following components:

EOF

    if [[ -n "$beacon_service" ]]; then
        echo "1. Beacon Node ($beacon_service service) - $beacon_desc"
    fi
    
    if [[ -n "$validator_service" ]]; then
        echo "2. Validator Client ($validator_service service) - $validator_desc"
    fi
    
    cat << EOF

Configuration files are located in:
- Base configs: \$PROJECT_ROOT/configs/ (use PROJECT_ROOT for merge_client_config)
- Active configs: /etc/$client_name/

Data directories:
- Beacon data: /var/lib/$client_name/beacon
- Validator data: /var/lib/$client_name/validator

To manage services:
- Start: sudo systemctl start $beacon_service $validator_service
- Stop: sudo systemctl stop $beacon_service $validator_service
- Status: sudo systemctl status $beacon_service $validator_service
- Logs: sudo journalctl -fu $beacon_service $validator_service

=== Setup Complete ===
EOF
}

# 5. Temporary Directory Creation - create_temp_config_dir()
create_temp_config_dir() {
    local temp_dir="./tmp"
    
    if [[ ! -d "$temp_dir" ]]; then
        mkdir -p "$temp_dir"
        log_info "Created temporary directory: $temp_dir"
    fi
    
    echo "$temp_dir"
}

# 1. SCRIPT_DIR Pattern Duplication - get_script_directories()
get_script_directories() {
    # Get the directory of the calling script
    local script_dir
    script_dir="$(cd "$(dirname "${BASH_SOURCE[1]}")" && pwd)"
    local project_root
    project_root="$(cd "$script_dir/../.." && pwd)"
    
    # Export variables for use in calling script
    export SCRIPT_DIR="$script_dir"
    export PROJECT_ROOT="$project_root"
    
    log_info "Script directory: $script_dir"
    log_info "Project root: $project_root"
}

# Expand $VAR placeholders in config files (from exports.sh)
_expand_config_vars() {
    local file="$1"
    [[ ! -f "$file" ]] && return 1
    sed -i "s|\\\$LH|${LH:-127.0.0.1}|g; s|\\\$ENGINE_PORT|${ENGINE_PORT:-8551}|g; s|\\\$CONSENSUS_HOST|${CONSENSUS_HOST:-127.0.0.1}|g; s|\\\$MEV_HOST|${MEV_HOST:-127.0.0.1}|g; s|\\\$MEV_PORT|${MEV_PORT:-18550}|g" "$file"
}

# 6. Configuration Merging - merge_client_config()
merge_client_config() {
    local client_name="$1"
    local config_type="$2"
    local base_config="$3"
    local custom_config="$4"
    local output_config="$5"
    local tmp_output
    local target_config
    local target_mode
    local target_owner
    
    log_info "Merging $client_name $config_type configuration..."
    
    # Create temp directory if it doesn't exist
    create_temp_config_dir > /dev/null
    
    # Check if files exist
    if [[ ! -f "$base_config" ]]; then
        log_error "Base config not found: $base_config"
        return 1
    fi
    
    if [[ ! -f "$custom_config" ]]; then
        log_error "Custom config not found: $custom_config"
        return 1
    fi
    
    # Merge based on file type (Nethermind uses .cfg with JSON content)
    case "$base_config" in
        *.json|*.cfg)
            if command_exists jq; then
                # Follow symlinks so the real config is updated instead of the link
                # being replaced, and remember the target metadata to restore it.
                if ! target_config="$(readlink -f "$output_config" 2>/dev/null)"; then
                    target_config="$output_config"
                fi
                target_mode=""
                target_owner=""
                if [[ -e "$target_config" ]]; then
                    target_mode="$(stat -c '%a' "$target_config" 2>/dev/null || true)"
                    target_owner="$(stat -c '%u:%g' "$target_config" 2>/dev/null || true)"
                fi
                if ! tmp_output="$(mktemp "${target_config}.tmp.XXXXXX" 2>/dev/null)"; then
                    log_error "Failed to create temporary merge file: $output_config"
                    return 1
                fi
                if ! jq -s '.[0] * .[1]' "$base_config" "$custom_config" > "$tmp_output"; then
                    rm -f "$tmp_output" 2>/dev/null || true
                    log_error "Failed to merge JSON configuration: $output_config"
                    return 1
                fi
                if [[ -n "$target_mode" ]] && ! chmod "$target_mode" "$tmp_output"; then
                    rm -f "$tmp_output" 2>/dev/null || true
                    log_error "Failed to preserve mode on merged JSON configuration: $output_config"
                    return 1
                fi
                if [[ -n "$target_owner" ]] && \
                   [[ "$(stat -c '%u:%g' "$tmp_output" 2>/dev/null || true)" != "$target_owner" ]] && \
                   ! chown "$target_owner" "$tmp_output" 2>/dev/null; then
                    rm -f "$tmp_output" 2>/dev/null || true
                    log_error "Failed to preserve owner on merged JSON configuration: $output_config"
                    return 1
                fi
                if ! mv -f "$tmp_output" "$target_config"; then
                    rm -f "$tmp_output" 2>/dev/null || true
                    log_error "Failed to move merged JSON configuration into place: $output_config"
                    return 1
                fi
            else
                log_error "jq not found, cannot merge JSON configs"
                return 1
            fi
            ;;
        *.yaml|*.yml)
            # Manual YAML merge: copy base config and append custom config
            cp "$base_config" "$output_config"
            if [[ -f "$custom_config" ]]; then
                {
                    echo ""
                    echo "# Custom configuration overrides"
                    cat "$custom_config"
                } >> "$output_config"
            fi
            _expand_config_vars "$output_config"
            ;;
        *.toml)
            # For TOML, concatenate then expand variables from exports.sh
            cat "$base_config" "$custom_config" > "$output_config"
            _expand_config_vars "$output_config"
            ;;
        *)
            log_error "Unsupported config format: $base_config"
            return 1
            ;;
    esac
    
    if [[ -f "$output_config" ]]; then
        log_info "Configuration merged successfully: $output_config"
        return 0
    else
        log_error "Failed to merge configuration"
        return 1
    fi
}

# =============================================================================
# UTILITY FUNCTIONS
# =============================================================================

# Escape a string for use inside a JSON string literal (all C0 control chars)
json_escape() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//$'\n'/\\n}"
    value="${value//$'\r'/\\r}"
    value="${value//$'\t'/\\t}"
    local out="" ch esc
    local i
    local LC_ALL=C
    for ((i = 0; i < ${#value}; i++)); do
        ch="${value:i:1}"
        if [[ "$ch" < $'\x20' ]]; then
            printf -v esc '\\u%04x' "'$ch"
            out+="$esc"
        else
            out+="$ch"
        fi
    done
    printf '%s' "$out"
}

# Append text to file only if not already present
append_once() {
    local file="$1"
    shift
    local text="$*"
    
    if [[ ! -f "$file" ]] || ! grep -Fqx -- "$text" "$file"; then
        echo "$text" | sudo tee -a "$file" >/dev/null
    fi
}
