#!/bin/bash

# Eth2 Quick Start - One-Liner Bootstrap Installer
# Usage: curl -fsSL https://raw.githubusercontent.com/chimera-defi/eth2-quickstart/master/install.sh | sudo bash
#
# This script bootstraps the Eth2 Quick Start installation by:
# 1. Checking prerequisites (root, git)
# 2. Cloning/updating the repository
# 3. Launching the configuration wizard
#
# IMPORTANT: This is a bootstrap script that runs BEFORE the repo is cloned,
# so it defines colors locally. After cloning, it sources common_functions.sh.

set -e

# =============================================================================
# BOOTSTRAP COLORS (defined locally because this runs before repo is cloned)
# =============================================================================
GREEN='\033[0;32m'
BLUE='\033[0;34m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Bootstrap logging (before common_functions.sh is available)
bootstrap_log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

bootstrap_log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Root runs scripts and sources files from INSTALL_DIR. Refuse symlinks,
# non-root ownership, or group/world-writable trees so an unprivileged user
# cannot plant code that executes as root.
check_root_owned_tree() {
    local dir="$1"
    local critical owner mode
    if [[ -L "$dir" ]]; then
        bootstrap_log_error "Refusing symlinked install directory: $dir"
        return 1
    fi
    if [[ ! -d "$dir" ]]; then
        bootstrap_log_error "Install directory is not a directory: $dir"
        return 1
    fi
    owner="$(stat -c '%u' "$dir" 2>/dev/null || true)"
    mode="$(stat -c '%a' "$dir" 2>/dev/null || true)"
    if [[ "$owner" != "0" ]]; then
        bootstrap_log_error "Refusing install directory not owned by root (uid 0): $dir"
        return 1
    fi
    if [[ -n "$mode" ]] && (( (8#$mode & 8#022) != 0 )); then
        bootstrap_log_error "Refusing group/world-writable install directory: $dir"
        return 1
    fi
    for critical in "$dir/.git" "$dir/lib" "$dir/lib/common_functions.sh" "$dir/install/utils/configure.sh"; do
        if [[ -L "$critical" ]]; then
            bootstrap_log_error "Refusing symlinked path in install tree: $critical"
            return 1
        fi
    done
    if [[ -n "$(find "$dir" -xdev ! -user 0 -print -quit 2>/dev/null)" ]]; then
        bootstrap_log_error "Refusing install tree containing files not owned by root: $dir"
        return 1
    fi
    return 0
}

# =============================================================================
# CONFIGURATION
# =============================================================================
REPO_URL="${ETH2_REPO_URL:-https://github.com/chimera-defi/eth2-quickstart.git}"
INSTALL_DIR="${ETH2_INSTALL_DIR:-$HOME/.eth2-quickstart}"
REF="${ETH2_REF:-${ETH2_BRANCH:-master}}"

print_help() {
    echo ""
    echo "Eth2 Quick Start - One-Liner Installer"
    echo ""
    echo "Usage:"
    echo "  curl -fsSL https://.../install.sh | sudo bash"
    echo "  curl -fsSL https://.../install.sh | sudo bash -s -- --non-interactive"
    echo "  curl -fsSL https://.../install.sh | sudo bash -s -- --interactive"
    echo ""
    echo "Options:"
    echo "  --vibe, --non-interactive  Non-interactive mode with sensible defaults"
    echo "  --interactive              Force whiptail TUI mode (requires a TTY)"
    echo "  --help                     Show this help message"
    echo ""
    echo "Environment Variables:"
    echo "  ETH2_REPO_URL         Git repository URL/path (default: github.com/chimera-defi/eth2-quickstart.git)"
    echo "  ETH2_INSTALL_DIR      Installation directory (default: \$HOME/.eth2-quickstart)"
    echo "  ETH2_REF              Git ref to use (branch/tag/commit; default: master)"
    echo "  ETH2_BRANCH           Legacy alias for branch (used if ETH2_REF is unset)"
    echo "  ETH2_NON_INTERACTIVE  Force non-interactive mode (1/true/yes)"
    echo ""
}

NON_INTERACTIVE=false
FORCE_INTERACTIVE=false
for arg in "$@"; do
    case "$arg" in
        --vibe|--non-interactive)
            NON_INTERACTIVE=true
            ;;
        --interactive)
            FORCE_INTERACTIVE=true
            ;;
        --help|-h)
            print_help
            exit 0
            ;;
        *)
            bootstrap_log_error "Unknown option: $arg"
            echo "Run 'bash install.sh --help' for supported options." >&2
            exit 2
            ;;
    esac
done

if [[ "$NON_INTERACTIVE" == "true" && "$FORCE_INTERACTIVE" == "true" ]]; then
    bootstrap_log_error "Choose only one mode: --non-interactive/--vibe OR --interactive"
    exit 1
fi

if [[ "${ETH2_NON_INTERACTIVE:-}" =~ ^(1|true|TRUE|yes|YES)$ ]]; then
    NON_INTERACTIVE=true
fi

# =============================================================================
# MAIN BOOTSTRAP LOGIC
# =============================================================================

echo ""
echo -e "${GREEN}==================================================${NC}"
echo -e "${GREEN}       Eth2 Quick Start - One-Liner Setup         ${NC}"
echo -e "${GREEN}==================================================${NC}"
echo ""

# Display the TWO-PHASE security model
echo -e "${YELLOW}==================================================${NC}"
echo -e "${YELLOW}  ⚠️  IMPORTANT: TWO-PHASE SECURITY MODEL  ⚠️     ${NC}"
echo -e "${YELLOW}==================================================${NC}"
echo ""
echo "This installation follows a secure TWO-PHASE process:"
echo ""
echo -e "  ${BLUE}Phase 1${NC} (as root):"
echo "    - System hardening (SSH, firewall, intrusion detection)"
echo "    - Creates secure user account"
echo -e "    - ${RED}REQUIRES REBOOT${NC} after completion"
echo ""
echo -e "  ${BLUE}Phase 2${NC} (as new user, after reboot):"
echo "    - Ethereum client installation"
echo "    - MEV solution setup"
echo "    - Final security validation"
echo ""
echo -e "${RED}You MUST reboot between phases to verify SSH access.${NC}"
echo ""

# Check if running as root (required for git clone, apt install)
# For curl|bash: use "curl ... | sudo bash"
bootstrap_log_info "Checking system requirements..."
if [[ "$(id -u)" -ne 0 ]]; then
    bootstrap_log_error "This script must be run as root to setup the initial environment."
    echo ""
    echo "Please run: curl -fsSL https://raw.githubusercontent.com/chimera-defi/eth2-quickstart/master/install.sh | sudo bash"
    echo ""
    exit 1
fi

# Check for required download command
download_cmd=""
for cmd in curl wget; do
    if command -v "$cmd" &>/dev/null; then
        download_cmd="$cmd"
        break
    fi
done

if [[ -z "$download_cmd" ]]; then
    bootstrap_log_error "Neither curl nor wget is installed."
    bootstrap_log_error "Install one of them and re-run the installer."
    exit 1
fi
bootstrap_log_info "Found $download_cmd"

# Install git if not present
if ! command -v git &>/dev/null; then
    bootstrap_log_info "Installing git..."
    apt-get update && apt-get install -y git
fi

# Clone or update repository
if [[ -e "$INSTALL_DIR" || -L "$INSTALL_DIR" ]]; then
    if ! check_root_owned_tree "$INSTALL_DIR"; then
        exit 1
    fi
    bootstrap_log_info "Updating existing repository at $INSTALL_DIR..."
    cd "$INSTALL_DIR"
    git fetch origin "$REF"
    git checkout -f FETCH_HEAD
else
    bootstrap_log_info "Cloning repository to $INSTALL_DIR..."
    git clone "$REPO_URL" "$INSTALL_DIR"
    cd "$INSTALL_DIR"
    git fetch origin "$REF"
    git checkout -f FETCH_HEAD
fi

if ! check_root_owned_tree "$INSTALL_DIR"; then
    exit 1
fi

bootstrap_log_info "Repository ready at $INSTALL_DIR"

# =============================================================================
# HANDOVER TO WIZARD (now we can use common_functions.sh)
# =============================================================================

# Source common_functions.sh for better logging
# shellcheck source=/dev/null
if [[ -f "$INSTALL_DIR/lib/common_functions.sh" ]]; then
    source "$INSTALL_DIR/lib/common_functions.sh"
fi

log_info "Starting configuration wizard..."
echo ""
echo -e "${YELLOW}Tip: one-liner install now auto-falls back to non-interactive mode when stdin is a pipe.${NC}"
echo -e "  ${BLUE}curl -fsSL https://raw.githubusercontent.com/chimera-defi/eth2-quickstart/master/install.sh | sudo bash -s -- --interactive${NC}"
echo -e "  ${BLUE}curl -fsSL https://raw.githubusercontent.com/chimera-defi/eth2-quickstart/master/install.sh | sudo bash -s -- --non-interactive${NC}"
echo ""

# Make scripts executable
chmod +x "$INSTALL_DIR/install/utils/configure.sh"
chmod +x "$INSTALL_DIR/run_1.sh"
chmod +x "$INSTALL_DIR/run_2.sh"

# Launch the configuration wizard
# Auto-fallback: one-liner usage usually has stdin piped; avoid blocked TUI interactions.
if [[ "$NON_INTERACTIVE" == "false" && "$FORCE_INTERACTIVE" == "false" && ! -t 0 ]]; then
    log_warn "Installer stdin is a pipe; using non-interactive mode to avoid blocked TUI input."
    NON_INTERACTIVE=true
fi

if [[ "$FORCE_INTERACTIVE" == "true" && ! -c /dev/tty ]]; then
    log_error "Interactive mode requested, but /dev/tty is unavailable."
    log_error "Re-run with --non-interactive."
    exit 1
fi

if [[ "$NON_INTERACTIVE" == "true" ]]; then
    log_info "Running in non-interactive mode (sensible defaults)..."
    "$INSTALL_DIR/install/utils/configure.sh" --non-interactive
else
    # Install whiptail only when interactive mode is used
    if ! command -v whiptail &>/dev/null; then
        bootstrap_log_info "Installing whiptail for configuration wizard..."
        apt-get update && apt-get install -y whiptail
    fi

    # If stdin is a pipe, redirect from terminal so whiptail can receive key input.
    if [[ -c /dev/tty ]] && ! [[ -t 0 ]]; then
        exec 0</dev/tty
    fi
    "$INSTALL_DIR/install/utils/configure.sh" --interactive
fi

# Display next steps
echo ""
echo -e "${GREEN}==================================================${NC}"
echo -e "${GREEN}  Configuration Complete!                          ${NC}"
echo -e "${GREEN}==================================================${NC}"
echo ""
echo "Generated scripts are ready in: $INSTALL_DIR"
echo ""
echo -e "${YELLOW}Next Steps:${NC}"
echo ""
echo "  1. Run Phase 1 (as root):"
echo -e "     ${BLUE}cd $INSTALL_DIR && ./install_phase1.sh${NC}"
echo ""
echo "  2. REBOOT the system:"
echo -e "     ${BLUE}sudo reboot${NC}"
echo ""
echo "  3. SSH back in as the new user and run Phase 2:"
echo -e "     ${BLUE}cd ~/eth2-quickstart && ./install_phase2.sh${NC}"
echo ""
echo -e "${RED}⚠️  Do NOT skip the reboot - it verifies your SSH access!${NC}"
echo ""
