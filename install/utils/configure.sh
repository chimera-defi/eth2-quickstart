#!/bin/bash

# Configuration Wizard for Eth2 Quick Start
# Uses whiptail to prompt the user and generates configuration files
#
# This script generates:
# 1. config/user_config.env - User-specific settings
# 2. install_phase1.sh - Phase 1: System hardening (run as root)
# 3. install_phase2.sh - Phase 2: Client installation (run as new user)
#
# IMPORTANT: The two-phase model preserves the security paradigm from run_1.sh/run_2.sh

set -e

# =============================================================================
# SETUP
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../" && pwd)"

# Source common functions for logging (required - no fallback)
# shellcheck source=../../lib/common_functions.sh
source "$ROOT_DIR/lib/common_functions.sh"

# Configuration paths
CONFIG_DIR="$ROOT_DIR/config"
CONFIG_FILE="$CONFIG_DIR/user_config.env"
PHASE1_SCRIPT="$ROOT_DIR/install_phase1.sh"
PHASE2_SCRIPT="$ROOT_DIR/install_phase2.sh"

# =============================================================================
# ARGUMENT PARSING
# =============================================================================

VIBE_MODE=false
FORCE_INTERACTIVE=false
for arg in "$@"; do
    case "$arg" in
        --vibe|--non-interactive)
            VIBE_MODE=true
            ;;
        --interactive)
            FORCE_INTERACTIVE=true
            ;;
        --help|-h)
            echo ""
            echo "Eth2 Quick Start - Configuration Wizard"
            echo ""
            echo "Usage: ./configure.sh [options]"
            echo ""
            echo "Options:"
            echo "  --vibe, --non-interactive  Non-interactive mode with sensible defaults"
            echo "  --interactive              Force whiptail TUI mode (requires a TTY)"
            echo "  --help                     Show this help message"
            echo ""
            echo "Environment Variables:"
            echo "  ETH2_NON_INTERACTIVE=1     Force non-interactive mode"
            echo ""
            exit 0
            ;;
        *)
            log_error "Unknown option: $arg"
            echo "Run 'bash install/utils/configure.sh --help' for supported options." >&2
            exit 2
            ;;
    esac
done

if [[ "$VIBE_MODE" == "true" && "$FORCE_INTERACTIVE" == "true" ]]; then
    log_error "Choose only one mode: --non-interactive/--vibe OR --interactive"
    exit 1
fi

if [[ "${ETH2_NON_INTERACTIVE:-}" =~ ^(1|true|TRUE|yes|YES)$ ]]; then
    VIBE_MODE=true
fi

can_use_whiptail_tui() {
    [[ -c /dev/tty ]] && [[ -r /dev/tty ]] && [[ -w /dev/tty ]] && [[ "${TERM:-}" != "dumb" ]]
}

if [[ "$VIBE_MODE" == "false" && "$FORCE_INTERACTIVE" == "false" ]] && ! can_use_whiptail_tui; then
    log_warn "No usable TTY detected; auto-falling back to non-interactive mode."
    VIBE_MODE=true
fi

if [[ "$FORCE_INTERACTIVE" == "true" ]] && ! can_use_whiptail_tui; then
    log_error "Interactive mode requested, but no usable TTY is available."
    log_error "Use --non-interactive (or set ETH2_NON_INTERACTIVE=1) instead."
    exit 1
fi

# Ensure config directory exists (only after argument validation succeeds)
mkdir -p "$CONFIG_DIR"

# =============================================================================
# HARDWARE & WHIPTAIL HELPERS (from common_functions.sh)
# =============================================================================
# Uses: detect_hardware_profile(), get_recommended_clients() from common_functions.sh
# Uses: whiptail_yesno() from common_functions.sh

show_yesno() {
    whiptail_yesno "Eth2 Quick Start" "$1"
}

# =============================================================================
# VIBE MODE (NON-INTERACTIVE DEFAULTS)
# =============================================================================

if [[ "$VIBE_MODE" == "true" ]]; then
    log_info "Running in vibe mode - using sensible defaults based on hardware..."
    
    HARDWARE_PROFILE=$(detect_hardware_profile)
    read -r REC_EXEC REC_CONS <<< "$(get_recommended_clients "$HARDWARE_PROFILE")"
    
    # Set defaults
    NETWORK="mainnet"
    EXEC_CLIENT="$REC_EXEC"
    CONS_CLIENT="$REC_CONS"
    MEV_CHOICE="mev-boost"
    GRAFITTI="Eth2QuickStart"
    # A rerun rewrites the config below, so keep the address already saved there.
    if ! is_valid_fee_recipient "${FEE_RECIPIENT:-}" && [[ -f "$CONFIG_FILE" ]]; then
        # shellcheck source=/dev/null
        FEE_RECIPIENT="$(source "$CONFIG_FILE" >/dev/null 2>&1; printf '%s' "${FEE_RECIPIENT:-}")"
    fi
    if ! ETH2_NON_INTERACTIVE=1 require_fee_recipient; then
        FEE_RECIPIENT=""
        log_warn "FEE_RECIPIENT is not set; Phase 2 will stop until it is added to $CONFIG_FILE."
    fi
    
    log_info "Hardware profile: $HARDWARE_PROFILE"
    log_info "Network: $NETWORK"
    log_info "Execution client: $EXEC_CLIENT"
    log_info "Consensus client: $CONS_CLIENT"
    log_info "MEV solution: $MEV_CHOICE"
    
else
    # =============================================================================
    # INTERACTIVE MODE (WHIPTAIL TUI)
    # =============================================================================
    
    # Redirect stdin from terminal when it's a pipe (e.g. curl|bash) - whiptail needs
    # terminal input for OK/Enter to work
    if [[ -c /dev/tty ]] && ! [[ -t 0 ]]; then
        exec 0</dev/tty
    fi
    
    # Check if whiptail is installed
    if ! command -v whiptail &>/dev/null; then
        log_error "Whiptail not found. Installing..."
        if command -v sudo &>/dev/null; then
            sudo apt-get update && sudo apt-get install -y whiptail
        else
            apt-get update && apt-get install -y whiptail
        fi
    fi
    
    # Welcome message (</dev/tty fixes OK button when run via "curl | bash")
    whiptail --title "Eth2 Quick Start Wizard" --msgbox "Welcome to the Ethereum Node Setup Wizard.\n\nThis tool will guide you through configuring your node.\n\nIMPORTANT: Installation happens in TWO PHASES:\n  Phase 1: System hardening (as root, requires reboot)\n  Phase 2: Client installation (as new user)\n\nConfiguration will be saved to:\n  $CONFIG_FILE" 16 70 </dev/tty
    
    # 1. Network Selection
    NETWORK=$(whiptail --title "Network Selection" --menu "Choose the Ethereum Network:" 15 60 1 \
        "mainnet" "Ethereum Mainnet (Real Value)" 3>&1 1>&2 2>&3 </dev/tty)
    if [[ $? -ne 0 ]]; then exit 0; fi
    
    # 2. Hardware Profile Detection
    HARDWARE_PROFILE=$(detect_hardware_profile)
    
    HARDWARE=$(whiptail --title "Hardware Profile" --menu "Detected: ${HARDWARE_PROFILE}-end system\n\nSelect your hardware profile:" 16 70 3 \
        "high" "High-End (32GB+ RAM, 2TB+ NVMe) - Best Performance" \
        "mid" "Mid-Range (16GB RAM, SSD) - Balanced" \
        "low" "Low-Resource (8GB RAM) - Efficiency First" \
        --default-item "$HARDWARE_PROFILE" 3>&1 1>&2 2>&3 </dev/tty)
    if [[ $? -ne 0 ]]; then HARDWARE="$HARDWARE_PROFILE"; fi
    
    # Get recommended clients based on hardware
    read -r REC_EXEC REC_CONS <<< "$(get_recommended_clients "$HARDWARE")"
    
    # 3. Client Selection
    if show_yesno "Based on your hardware ($HARDWARE), we recommend:\n\nExecution: $REC_EXEC\nConsensus: $REC_CONS\n\nDo you want to use these defaults?"; then
        EXEC_CLIENT="$REC_EXEC"
        CONS_CLIENT="$REC_CONS"
    else
        # Manual execution client selection
        EXEC_CLIENT=$(whiptail --title "Execution Client" --menu "Select Execution Client:" 18 70 6 \
            "geth" "Geth (Go) - Stable, Popular" \
            "nethermind" "Nethermind (C#) - Enterprise Features" \
            "besu" "Besu (Java) - Enterprise, Modular" \
            "erigon" "Erigon (Go) - Archival/Fast Sync" \
            "reth" "Reth (Rust) - High Performance" \
            "nimbus_eth1" "Nimbus (Nim) - Lightweight" 3>&1 1>&2 2>&3 </dev/tty)
        if [[ $? -ne 0 ]]; then EXEC_CLIENT="geth"; fi
        
        # Manual consensus client selection
        CONS_CLIENT=$(whiptail --title "Consensus Client" --menu "Select Consensus Client:" 18 70 6 \
            "prysm" "Prysm (Go) - Popular, User-Friendly" \
            "lighthouse" "Lighthouse (Rust) - Secure, Fast" \
            "teku" "Teku (Java) - Institutional Grade" \
            "nimbus" "Nimbus (Nim) - Lightweight" \
            "lodestar" "Lodestar (TypeScript) - JS Ecosystem" \
            "grandine" "Grandine (Rust) - Fast Sync (Beta)" 3>&1 1>&2 2>&3 </dev/tty)
        if [[ $? -ne 0 ]]; then CONS_CLIENT="prysm"; fi
    fi
    
    # 4. MEV Selection
    MEV_CHOICE=$(whiptail --title "MEV Configuration" --menu "Select MEV Solution (for validator rewards):\n\nMEV-Boost is recommended for most users." 16 75 3 \
        "mev-boost" "MEV-Boost (RECOMMENDED) - Standard, Stable" \
        "commit-boost" "Commit-Boost (Advanced) - Modular, Experimental" \
        "none" "None - Skip MEV (Not Recommended)" 3>&1 1>&2 2>&3 </dev/tty)
    if [[ $? -ne 0 ]]; then MEV_CHOICE="mev-boost"; fi
    
    # 5. Fee Recipient (validated and persisted by the shared helper)
    if ! require_fee_recipient; then
        exit 1
    fi
    
    # 6. Graffiti
    GRAFITTI=$(whiptail --title "Graffiti" --inputbox "Enter your validator graffiti:\n\n(This public note appears on blocks you propose)" 12 70 "Eth2QuickStart" 3>&1 1>&2 2>&3 </dev/tty)
    if [[ $? -ne 0 ]] || [[ -z "$GRAFITTI" ]]; then 
        GRAFITTI="Eth2QuickStart"
    fi
fi

# =============================================================================
# GENERATE USER CONFIGURATION
# =============================================================================

log_info "Generating user configuration..."

shell_single_quote() {
    local value="$1"
    printf "'%s'" "${value//\'/\'\\\'\'}"
}

NETWORK_Q="$(shell_single_quote "$NETWORK")"
if [[ -n "$FEE_RECIPIENT" ]]; then
    FEE_RECIPIENT_Q="$(shell_single_quote "$FEE_RECIPIENT")"
    FEE_RECIPIENT_LINE="export FEE_RECIPIENT=$FEE_RECIPIENT_Q"
else
    FEE_RECIPIENT_LINE="# export FEE_RECIPIENT=''  # REQUIRED before Phase 2"
fi
GRAFITTI_Q="$(shell_single_quote "$GRAFITTI")"
EXEC_CLIENT_Q="$(shell_single_quote "$EXEC_CLIENT")"
CONS_CLIENT_Q="$(shell_single_quote "$CONS_CLIENT")"
MEV_CHOICE_Q="$(shell_single_quote "$MEV_CHOICE")"

cat > "$CONFIG_FILE" << EOF
# Auto-generated by configure.sh on $(date)
# User Configuration for Eth2 Quick Start

# Network Selection
export ETH_NETWORK=$NETWORK_Q

# Your ETH address for validator rewards
${FEE_RECIPIENT_LINE}

# Validator graffiti (shown on proposed blocks)
export GRAFITTI=$GRAFITTI_Q

# Selected Clients
export EXEC_CLIENT=$EXEC_CLIENT_Q
export CONS_CLIENT=$CONS_CLIENT_Q

# MEV Configuration
export MEV_SOLUTION=$MEV_CHOICE_Q
EOF

log_info "Configuration saved to: $CONFIG_FILE"

# =============================================================================
# GENERATE PHASE 1 SCRIPT (System Hardening)
# =============================================================================

log_info "Generating Phase 1 script (system hardening)..."

cat > "$PHASE1_SCRIPT" << 'PHASE1_EOF'
#!/bin/bash

# Eth2 Quick Start - Phase 1: System Hardening
# Run as root or with sudo (re-execs with sudo if run as non-root user)
#
# After this script completes:
# 1. REBOOT the system
# 2. SSH back in as the new user
# 3. Run install_phase2.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Source exports.sh for safety settings and configuration
# shellcheck source=exports.sh
source "$SCRIPT_DIR/exports.sh"

# Source common functions
# shellcheck source=lib/common_functions.sh
source "$SCRIPT_DIR/lib/common_functions.sh"

# Require root - re-exec with sudo if running as non-root (preserves SUDO_USER for key collection)
require_sudo_or_root "$@"

echo ""
echo "=============================================="
echo "  Phase 1: System Hardening"
echo "=============================================="
echo ""

log_info "Running Phase 1 - System hardening and user setup..."
log_info "This will:"
log_info "  - Update system packages"
log_info "  - Configure SSH security"
log_info "  - Create secure user account"
log_info "  - Setup firewall and intrusion detection"
echo ""

# Run the main security setup script
if ! "$SCRIPT_DIR/run_1.sh"; then
    log_error "Phase 1 failed. Please check the output above."
    exit 1
fi

echo ""
echo "=============================================="
echo "  Phase 1 Complete!"
echo "=============================================="
echo ""
log_warn "⚠️  IMPORTANT: You MUST reboot now!"
echo ""
echo "Next steps:"
echo "  1. Note the SSH credentials shown above"
echo "  2. Reboot: sudo reboot"
echo "  3. SSH back in as the NEW user"
echo "  4. Run: cd ~/eth2-quickstart && ./install_phase2.sh"
echo ""
log_error "Do NOT skip the reboot - security changes require it!"
echo ""
PHASE1_EOF

chmod +x "$PHASE1_SCRIPT"
log_info "Phase 1 script created: $PHASE1_SCRIPT"

# =============================================================================
# GENERATE PHASE 2 SCRIPT (Client Installation)
# =============================================================================

log_info "Generating Phase 2 script (client installation)..."

cat > "$PHASE2_SCRIPT" << PHASE2_EOF
#!/bin/bash

# Eth2 Quick Start - Phase 2: Client Installation
# This script must be run as the NEW USER (not root)
#
# Prerequisites:
# 1. Phase 1 completed successfully
# 2. System has been rebooted
# 3. You are logged in as the new user

SCRIPT_DIR="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"
cd "\$SCRIPT_DIR"

# Source exports.sh for safety settings and configuration
# shellcheck source=exports.sh
source "\$SCRIPT_DIR/exports.sh"

# Source common functions
# shellcheck source=lib/common_functions.sh
source "\$SCRIPT_DIR/lib/common_functions.sh"

# Source user configuration (overrides exports.sh defaults)
# shellcheck source=config/user_config.env
if [[ -f "\$SCRIPT_DIR/config/user_config.env" ]]; then
    source "\$SCRIPT_DIR/config/user_config.env"
fi

echo ""
echo "=============================================="
echo "  Phase 2: Client Installation"
echo "=============================================="
echo ""

# Verify NOT running as root
if [[ \$EUID -eq 0 ]]; then
    log_error "This script must NOT be run as root!"
    log_error "Please login as the new user created in Phase 1."
    echo ""
    echo "If you just rebooted, SSH in as the new user:"
    echo "  ssh <username>@<server-ip>"
    echo ""
    exit 1
fi

log_info "Running Phase 2 - Client installation..."
log_info "Configuration:"
log_info "  Network: \${ETH_NETWORK:-mainnet}"
log_info "  Execution: $EXEC_CLIENT"
log_info "  Consensus: $CONS_CLIENT"
log_info "  MEV: $MEV_CHOICE"
echo ""

# Install execution client
log_info "Installing execution client: $EXEC_CLIENT..."
if ! "\$SCRIPT_DIR/install/execution/${EXEC_CLIENT}.sh"; then
    log_error "Failed to install execution client: $EXEC_CLIENT"
    exit 1
fi
log_info "Execution client installed successfully!"

# Install consensus client
log_info "Installing consensus client: $CONS_CLIENT..."
if ! "\$SCRIPT_DIR/install/consensus/${CONS_CLIENT}.sh"; then
    log_error "Failed to install consensus client: $CONS_CLIENT"
    exit 1
fi
log_info "Consensus client installed successfully!"

# Install MEV solution
case "$MEV_CHOICE" in
    "mev-boost")
        log_info "Installing MEV-Boost..."
        if ! "\$SCRIPT_DIR/install/mev/install_mev_boost.sh"; then
            log_warn "MEV-Boost installation failed (optional component)"
        else
            log_info "MEV-Boost installed successfully!"
        fi
        ;;
    "commit-boost")
        log_info "Installing Commit-Boost..."
        if ! "\$SCRIPT_DIR/install/mev/install_commit_boost.sh"; then
            log_warn "Commit-Boost installation failed (optional component)"
        else
            log_info "Commit-Boost installed successfully!"
        fi
        ;;
    "none")
        log_info "Skipping MEV installation as configured."
        ;;
esac

# Run health check if available
if [[ -x "\$SCRIPT_DIR/install/utils/doctor.sh" ]]; then
    echo ""
    log_info "Running health check..."
    "\$SCRIPT_DIR/install/utils/doctor.sh" || true
fi

echo ""
echo "=============================================="
echo "  Phase 2 Complete!"
echo "=============================================="
echo ""
log_info "Your Ethereum node is now installed!"
echo ""
echo "Installed components:"
echo "  - Execution: $EXEC_CLIENT"
echo "  - Consensus: $CONS_CLIENT"
echo "  - MEV: $MEV_CHOICE"
echo ""
echo "Next steps:"
echo "  1. Start the execution client: sudo systemctl start eth1"
echo "  2. Start the consensus client: sudo systemctl start cl"
echo "  3. Monitor logs: sudo journalctl -fu eth1 -fu cl"
echo ""
echo "For SSL/RPC setup, see: ./install/ssl/install_acme_ssl.sh"
echo ""
PHASE2_EOF

chmod +x "$PHASE2_SCRIPT"
log_info "Phase 2 script created: $PHASE2_SCRIPT"

# =============================================================================
# SUMMARY
# =============================================================================

echo ""
echo "=============================================="
echo "  Configuration Complete!"
echo "=============================================="
echo ""
log_info "Generated files:"
echo "  - $CONFIG_FILE"
echo "  - $PHASE1_SCRIPT"
echo "  - $PHASE2_SCRIPT"
echo ""
echo "Your configuration:"
echo "  Network:    $NETWORK"
echo "  Execution:  $EXEC_CLIENT"
echo "  Consensus:  $CONS_CLIENT"
echo "  MEV:        $MEV_CHOICE"
echo "  Graffiti:   $GRAFITTI"
echo ""

if [[ "$VIBE_MODE" != "true" ]]; then
    # Interactive confirmation
    if show_yesno "Configuration complete!\n\nWould you like to run Phase 1 now?\n\n(This will start system hardening)"; then
        clear
        log_info "Starting Phase 1..."
        exec "$PHASE1_SCRIPT"
    else
        clear
        echo ""
        log_info "Setup complete. Run Phase 1 when ready:"
        echo ""
        echo "  cd $ROOT_DIR"
        echo "  sudo ./install_phase1.sh"
        echo ""
    fi
fi
