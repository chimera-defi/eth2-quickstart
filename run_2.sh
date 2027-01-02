#!/bin/bash

# System Setup Script - Phase 2
# This script should be run as the non-root user.
# It installs execution/consensus clients and optional MEV tooling.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR" || exit 1
source "$SCRIPT_DIR/exports.sh"
source "$SCRIPT_DIR/lib/common_functions.sh"

print_usage() {
    cat <<'EOF'
Usage: ./run_2.sh [options]

Phase 2: client installation. Run as the configured non-root user after Phase 1 + reboot.

Options:
  --execution=NAME   Install execution client (geth, besu, erigon, nethermind, nimbus_eth1, reth, ethrex)
  --consensus=NAME   Install consensus client (prysm, lighthouse, lodestar, teku, nimbus, grandine)
  --mev=NAME         Install MEV (mev-boost, commit-boost, none)
  --ethgas           Install ETHGas with Commit-Boost (requires --mev=commit-boost)
  --skip-deps        Skip install_dependencies.sh (for CI when deps already installed)
  --help             Show this help

Examples:
  ./run_2.sh
  ./run_2.sh --execution=geth --consensus=prysm --mev=mev-boost
  ./run_2.sh --execution=besu --consensus=teku --mev=none --skip-deps
  ./run_2.sh --execution=geth --consensus=prysm --mev=commit-boost --ethgas
EOF
}

# Parse flags for non-interactive mode and help before any side effects.
EXECUTION_CLIENT=""
CONSENSUS_CLIENT=""
MEV_FLAG=""
ETHGAS_FLAG=false
SKIP_DEPS=false
UNKNOWN_OPTIONS=()
for arg in "$@"; do
    case "$arg" in
        --execution=*)
            EXECUTION_CLIENT="${arg#*=}"
            if [[ -z "$EXECUTION_CLIENT" ]]; then
                echo "Error: --execution requires a value (geth, besu, erigon, nethermind, nimbus_eth1, reth, ethrex)" >&2
                exit 2
            fi
            ;;
        --consensus=*)
            CONSENSUS_CLIENT="${arg#*=}"
            if [[ -z "$CONSENSUS_CLIENT" ]]; then
                echo "Error: --consensus requires a value (prysm, lighthouse, lodestar, teku, nimbus, grandine)" >&2
                exit 2
            fi
            ;;
        --mev=*)
            MEV_FLAG="${arg#*=}"
            if [[ -z "$MEV_FLAG" ]]; then
                echo "Error: --mev requires a value (mev-boost, commit-boost, none)" >&2
                exit 2
            fi
            ;;
        --ethgas)
            ETHGAS_FLAG=true
            ;;
        --skip-deps)
            SKIP_DEPS=true
            ;;
        --help|-h)
            print_usage
            exit 0
            ;;
        *)
            UNKNOWN_OPTIONS+=("$arg")
            ;;
    esac
done
if [[ ${#UNKNOWN_OPTIONS[@]} -gt 0 ]]; then
    echo "Unknown option(s): ${UNKNOWN_OPTIONS[*]}" >&2
    print_usage >&2
    exit 2
fi
if [[ -n "$EXECUTION_CLIENT" ]]; then
    case "$EXECUTION_CLIENT" in
        geth|besu|erigon|nethermind|nimbus_eth1|reth|ethrex) ;;
        *)
            echo "Unknown execution client: $EXECUTION_CLIENT" >&2
            exit 1
            ;;
    esac
fi
if [[ -n "$CONSENSUS_CLIENT" ]]; then
    case "$CONSENSUS_CLIENT" in
        prysm|lighthouse|lodestar|teku|nimbus|grandine) ;;
        *)
            echo "Unknown consensus client: $CONSENSUS_CLIENT" >&2
            exit 1
            ;;
    esac
fi
if [[ -n "$MEV_FLAG" ]]; then
    case "$MEV_FLAG" in
        mev-boost|commit-boost|none) ;;
        *)
            echo "Unknown MEV: $MEV_FLAG (use mev-boost, commit-boost, or none)" >&2
            exit 1
            ;;
    esac
fi
if [[ "$ETHGAS_FLAG" == "true" && "$MEV_FLAG" != "commit-boost" ]]; then
    log_error "ETHGas requires --mev=commit-boost (got --mev=${MEV_FLAG:-none})"
    exit 1
fi
FLAGS_MODE=false
[[ -n "$EXECUTION_CLIENT" || -n "$CONSENSUS_CLIENT" || -n "$MEV_FLAG" ]] && FLAGS_MODE=true

LOG_DIR="$SCRIPT_DIR/logs"
LOG_FILE="$LOG_DIR/run_2_$(date +%Y%m%d_%H%M%S).log"
ensure_directory "$LOG_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1
log_info "Log file: $LOG_FILE"

export DEBIAN_FRONTEND=noninteractive
export DEBIAN_PRIORITY=critical
export TZ=UTC

# Check if running as correct user (non-root)
check_user "$LOGIN_UNAME"

log_info "Starting system setup - Phase 2..."

# Check system compatibility first
if ! check_system_compatibility; then
    log_error "System compatibility check failed"
    exit 1
fi

# Require a valid fee recipient before installing any client
require_fee_recipient || exit 1
log_info "This script will install Ethereum clients and services"

# Install user-level dependencies (Phase 2 -- no sudo apt-get)
# System packages were installed by run_1.sh (Phase 1) as root.
if [[ "$SKIP_DEPS" != "true" ]]; then
    log_info "Installing user-level dependencies (Phase 2)..."
    if ! "$SCRIPT_DIR/install/utils/install_dependencies.sh" --phase2; then
        log_error "Failed to install user-level dependencies"
        exit 1
    fi
fi

# Verify client configs resolve correctly before client installation
log_info "Verifying client configuration files..."
if ! "$SCRIPT_DIR/install/utils/verify_client_configs.sh"; then
    log_error "Client config verification failed - check config paths and exports.sh"
    exit 1
fi

# Non-interactive path: install specified clients via flags
# Execution before consensus so beacon can connect to eth1 immediately (no connection-refused retries)
if [[ "$FLAGS_MODE" == "true" ]]; then
    # Validate ETHGas flag constraints
    if [[ "$ETHGAS_FLAG" == "true" && "$MEV_FLAG" != "commit-boost" ]]; then
        log_error "ETHGas requires --mev=commit-boost (got --mev=${MEV_FLAG:-none})"
        exit 1
    fi

    FAILED=0
    if [[ -n "$EXECUTION_CLIENT" ]]; then
        if [[ ! -s "$HOME/secrets/jwt.hex" ]]; then
            ensure_directory "$HOME/secrets"
            chmod 700 "$HOME/secrets"
            ensure_jwt_secret "$HOME/secrets/jwt.hex"
        fi
        case "$EXECUTION_CLIENT" in
            geth|besu|erigon|nethermind|nimbus_eth1|reth|ethrex)
                run_install_script "$SCRIPT_DIR/install/execution/${EXECUTION_CLIENT}.sh" "$EXECUTION_CLIENT" || FAILED=1
                ;;
            *)
                log_error "Unknown execution client: $EXECUTION_CLIENT"
                exit 1
                ;;
        esac
    fi
    if [[ -n "$CONSENSUS_CLIENT" ]]; then
        # eth1.service active != Engine API ready; consensus clients need 8551 listening.
        # Some clients/environments can exceed 90s before authrpc binds, especially in CI.
        if [[ -n "$EXECUTION_CLIENT" ]]; then
            ENGINE_WAIT_TIMEOUT="${ENGINE_API_WAIT_TIMEOUT:-90}"
            if [[ "${CI_E2E:-false}" == "true" && "${ENGINE_API_WAIT_TIMEOUT:-}" == "" ]]; then
                ENGINE_WAIT_TIMEOUT=180
            fi

            log_info "Waiting for Engine API (port ${ENGINE_PORT:-8551}, timeout ${ENGINE_WAIT_TIMEOUT}s) before consensus install..."
            if ! wait_for_engine_api "$ENGINE_WAIT_TIMEOUT"; then
                eth1_state="$(sudo systemctl is-active eth1 2>/dev/null || true)"
                eth1_failed="$(sudo systemctl is-failed eth1 2>/dev/null || true)"
                if [[ ( "$eth1_state" == "active" || "$eth1_state" == "activating" ) && "$eth1_failed" != "failed" ]]; then
                    log_warn "Engine API not ready yet, but eth1 is ${eth1_state} (not failed); continuing with consensus install. Heavyweight ELs (e.g. Besu on the JVM) can bind authrpc after this gate; the consensus client retries the Engine API, and service health is verified later."
                else
                    log_error "Engine API not ready and eth1 unhealthy (state=${eth1_state:-unknown}, failed=${eth1_failed:-unknown})"
                    FAILED=1
                fi
            fi
        fi
        case "$CONSENSUS_CLIENT" in
            prysm|lighthouse|lodestar|teku|nimbus|grandine)
                run_install_script "$SCRIPT_DIR/install/consensus/${CONSENSUS_CLIENT}.sh" "$CONSENSUS_CLIENT" || FAILED=1
                ;;
            *)
                log_error "Unknown consensus client: $CONSENSUS_CLIENT"
                exit 1
                ;;
        esac
    fi
    # Create dummy keys before Commit-Boost so signer can start during install (keys already in place).
    # Supported by helper: lighthouse, prysm.
    if [[ "${CI_E2E:-false}" == "true" && "$MEV_FLAG" == "commit-boost" ]]; then
        log_info "Creating dummy validator keys for Commit-Boost signer (before MEV install)"
        if [[ -f "$SCRIPT_DIR/test/lib/test_utils.sh" && -f "$SCRIPT_DIR/test/lib/e2e_dummy_validator_keys.sh" ]]; then
            LOG_PREFIX="E2E"
            # shellcheck source=test/lib/test_utils.sh
            source "$SCRIPT_DIR/test/lib/test_utils.sh"
            # shellcheck source=test/lib/e2e_dummy_validator_keys.sh
            source "$SCRIPT_DIR/test/lib/e2e_dummy_validator_keys.sh"
            if create_dummy_validator_keys "$CONSENSUS_CLIENT"; then
                log_info "Dummy validator keys created — signer will start during Commit-Boost install"
            else
                if [[ "$CONSENSUS_CLIENT" == "lighthouse" || "$CONSENSUS_CLIENT" == "prysm" ]]; then
                    log_error "Dummy validator key generation failed for $CONSENSUS_CLIENT (required for Commit-Boost signer E2E coverage)"
                    FAILED=1
                else
                    log_warn "Dummy validator key generation not available/failed for $CONSENSUS_CLIENT — signer may remain deferred"
                fi
            fi
        else
            log_error "E2E dummy key scripts not found"
            FAILED=1
        fi
    fi
    if [[ -n "$MEV_FLAG" && "$MEV_FLAG" != "none" ]]; then
        case "$MEV_FLAG" in
            mev-boost)
                run_install_script "$SCRIPT_DIR/install/mev/install_mev_boost.sh" "MEV-Boost" || FAILED=1
                ;;
            commit-boost)
                run_install_script "$SCRIPT_DIR/install/mev/install_commit_boost.sh" "Commit-Boost" || FAILED=1
                # Install ETHGas if requested (requires Commit-Boost)
                if [[ "$ETHGAS_FLAG" == "true" ]]; then
                    echo ""
                    log_info "Installing ETHGas add-on..."
                    log_info "ETHGas uses prebuilt images by default when Docker daemon is available."
                    log_info "CI_E2E harness may force source mode for containerized tests."
                    if ! run_install_script "$SCRIPT_DIR/install/mev/install_ethgas.sh" "ETHGas"; then
                        log_warn "Commit-Boost is still installed and functional without ETHGas"
                        FAILED=1
                    fi
                fi
                ;;
            *)
                log_error "Unknown MEV: $MEV_FLAG (use mev-boost, commit-boost, or none)"
                exit 1
                ;;
        esac
    fi
    if [[ $FAILED -eq 1 ]]; then
        exit 1
    fi
    log_info "Flag-based installation complete."
    # Skip to next steps / security validation
else
# Interactive path
# MEV Solution Selection (Step 1: Base MEV)
log_info "=== MEV Solution Selection ==="
echo
echo "⚠️  IMPORTANT: Choose ONE MEV solution (mutually exclusive):"
echo ""
echo "1. MEV-Boost (RECOMMENDED - stable, production-proven)"
echo "   → Standard MEV extraction via relays"
echo "   → Battle-tested by thousands of validators"
echo "   → Simple, reliable architecture"
echo ""
echo "2. Commit-Boost (EXPERIMENTAL - for advanced users)"
echo "   → Replaces MEV-Boost with modular architecture"
echo "   → MEV-Boost compatible + additional protocols"
echo "   → Support for preconfirmations, inclusion lists"
echo "   → Option to add ETHGas preconfirmation protocol"
echo ""
echo "3. Skip MEV installation (install later manually)"
echo ""
read -r -p "Select MEV option (1-3): " mev_choice
if ! validate_menu_choice "$mev_choice" 3; then
    log_warn "Invalid choice. Defaulting to MEV-Boost"
    mev_choice=1
fi

# Store base MEV choice
MEV_SELECTED="none"
ETHGAS_SELECTED=false

case "$mev_choice" in
    1)
        MEV_SELECTED="mev-boost"
        log_info "Selected: MEV-Boost (recommended)"
        ;;
    2)
        MEV_SELECTED="commit-boost"
        log_info "Selected: Commit-Boost (experimental)"
        
        # Step 2: ETHGas Add-on (only if Commit-Boost selected)
        echo ""
        log_info "=== ETHGas Add-on (Optional) ==="
        echo ""
        echo "ETHGas is a preconfirmation protocol that runs on Commit-Boost."
        echo "It enables validators to sell preconfirmations for additional revenue."
        echo ""
        echo "Requirements:"
        echo "  • Collateral deposit to ETHGas contract"
        echo "  • Rust build environment (5-10 minutes compile time)"
        echo "  • Additional configuration"
        echo ""
        read -r -p "Install ETHGas with Commit-Boost? (y/n): " ethgas_choice
        
        if [[ "$ethgas_choice" =~ ^[Yy]$ ]]; then
            ETHGAS_SELECTED=true
            log_info "ETHGas will be installed with Commit-Boost"
        else
            log_info "ETHGas will not be installed (can add later)"
        fi
        ;;
    3)
        MEV_SELECTED="none"
        log_info "MEV installation will be skipped"
        ;;
esac

# Client selection and installation
log_info "Starting client selection process..."
log_info "You can choose your clients interactively or use the default setup"

# Ask user if they want to use interactive selection
echo
echo "Would you like to:"
echo "1. Use interactive client selection (recommended)"
echo "2. Use default setup (Geth + Prysm + Selected MEV)"
echo
read -r -p "Select option (1/2): " client_choice
if ! validate_menu_choice "$client_choice" 2; then
    log_error "Invalid choice. Please select 1 or 2."
    exit 1
fi

# Function to install default clients (reduces code duplication)
# Consensus before execution (Prysm generates JWT)
install_default_clients() {
    log_info "Installing default clients (Geth + Prysm + Selected MEV)..."
    
    log_info "Installing Prysm..."
    if ! "$SCRIPT_DIR/install/consensus/prysm.sh"; then
        log_error "Failed to install Prysm"
        return 1
    fi

    log_info "Installing Geth..."
    if ! "$SCRIPT_DIR/install/execution/geth.sh"; then
        log_error "Failed to install Geth"
        return 1
    fi

    # Install selected MEV solution
    if ! install_mev_solution "$MEV_SELECTED" "$ETHGAS_SELECTED"; then
        log_error "Failed to install MEV solution"
        return 1
    fi

    log_info "All default Ethereum clients installed successfully!"
    if [[ "$ETHGAS_SELECTED" == "true" ]]; then
        log_info "Installed: Geth, Prysm, Commit-Boost, ETHGas"
    else
        log_info "Installed: Geth, Prysm, $MEV_SELECTED"
    fi
    
    return 0
}

# Function to install selected MEV solution
install_mev_solution() {
    local mev_type="$1"
    local install_ethgas="$2"
    
    case "$mev_type" in
        "mev-boost")
            log_info "Installing MEV-Boost..."
            if ! "$SCRIPT_DIR/install/mev/install_mev_boost.sh"; then
                log_error "Failed to install MEV-Boost"
                return 1
            fi
            log_info "✓ MEV-Boost installed successfully"
            ;;
            
        "commit-boost")
            log_info "Installing Commit-Boost..."
            if ! "$SCRIPT_DIR/install/mev/install_commit_boost.sh"; then
                log_error "Failed to install Commit-Boost"
                return 1
            fi
            log_info "✓ Commit-Boost installed successfully"
            
            # Install ETHGas if selected
            if [[ "$install_ethgas" == "true" ]]; then
                echo ""
                log_info "Installing ETHGas add-on..."
                log_warn "Building from Rust source (5-10 minutes)..."
                
                if ! "$SCRIPT_DIR/install/mev/install_ethgas.sh"; then
                    log_error "Failed to install ETHGas"
                    log_warn "Commit-Boost is still installed and functional"
                    return 1
                fi
                
                log_info "✓ ETHGas installed successfully"
                echo ""
                log_warn "⚠️  IMPORTANT: ETHGas Configuration Required"
                log_warn "1. Deposit collateral to ETHGas contract:"
                log_warn "   → Visit: https://app.ethgas.com/my-portfolio/accounts"
                log_warn "2. Configure your validator keys in Commit-Boost"
                log_warn "3. Review ETHGas config: ~/ethgas/config/ethgas.toml"
            fi
            ;;
            
        "none")
            log_info "Skipping MEV installation as requested"
            ;;
            
        *)
            log_error "Unknown MEV type: $mev_type"
            return 1
            ;;
    esac
    
    return 0
}

case "$client_choice" in
    1)
        log_info "Starting interactive client selection..."
        "$SCRIPT_DIR/install/utils/select_clients.sh"
        
        # Install selected MEV solution
        if [[ "$MEV_SELECTED" != "none" ]]; then
            echo
            log_info "=== Installing Selected MEV Solution ==="
            install_mev_solution "$MEV_SELECTED" "$ETHGAS_SELECTED"
        fi
        
        log_info "Please run the recommended install scripts from the client selection tool"
        log_info "Example: ./install/consensus/prysm.sh && ./install/execution/geth.sh"
        ;;
    2)
        if ! install_default_clients; then
            log_error "Failed to install default clients"
            exit 1
        fi
        ;;
    *)
        log_error "Invalid selection. Using default setup..."
        if ! install_default_clients; then
            log_error "Failed to install default clients"
            exit 1
        fi
        ;;
esac
fi

# Security hardening already applied in run_1.sh
log_info "Security hardening already applied in run_1.sh"

# Display next steps
cat << EOF

=== Next Steps ===

To expose your own uncensored geth RPC proxy for use, install nginx with SSL:

1. Switch to super user: sudo su
2. Run one of the following SSL setup commands:
   - ./install/ssl/install_acme_ssl.sh (Preferred - uses acme.sh)
   - ./install/ssl/install_ssl_certbot.sh (uses certbot with manual DNS verification)

If you are new to NGINX, strongly recommend running only './install/web/install_nginx.sh' first 
and confirming it works without SSL, locally, then remotely via your domain name.

Next step is to start syncing via:
- sudo systemctl start eth1
- Or try: ./install/utils/start.sh

=== Security Features Enabled ===
- File integrity monitoring (AIDE) - runs daily at 2 AM
- Security monitoring - runs every 15 minutes
- Network security restrictions applied
- Configuration files secured with proper permissions
- Firewall rules configured for all client ports

To verify security setup, run: ./install/security/test_security_fixes.sh
To view logs: ./install/utils/view_logs.sh [--list|--run1|--run2|--security]

=== Running Security Validation ===

EOF

# Run security validation (skip in CI E2E - run_1 not executed, security_monitor absent)
SECURITY_VALIDATION_FAILED=0
SECURITY_VALIDATION_LOG="$LOG_DIR/security_validation_$(date +%Y%m%d_%H%M%S).log"
if [[ "${CI_E2E:-}" != "true" ]]; then
    log_info "Running security validation..."

    if [[ -f "$SCRIPT_DIR/docs/validate_security_safe.sh" && -x "$SCRIPT_DIR/docs/validate_security_safe.sh" ]]; then
        log_info "Running code quality validation..."
        "$SCRIPT_DIR/docs/validate_security_safe.sh" 2>&1 | tee -a "$SECURITY_VALIDATION_LOG"
        VAL_EXIT=${PIPESTATUS[0]}
        if [[ $VAL_EXIT -ne 0 ]]; then
            log_error "Security code validation failed (exit $VAL_EXIT) - see output above"
            SECURITY_VALIDATION_FAILED=1
        fi
    else
        log_warn "Security validation script not found"
    fi

    if [[ -f "$SCRIPT_DIR/docs/server_security_validation.sh" && -x "$SCRIPT_DIR/docs/server_security_validation.sh" ]]; then
        log_info "Running server security validation..."
        "$SCRIPT_DIR/docs/server_security_validation.sh" 2>&1 | tee -a "$SECURITY_VALIDATION_LOG"
        VAL_EXIT=${PIPESTATUS[0]}
        if [[ $VAL_EXIT -ne 0 ]]; then
            log_error "Server security validation failed (exit $VAL_EXIT) - see output above"
            SECURITY_VALIDATION_FAILED=1
        fi
    else
        log_warn "Server security validation script not found"
    fi

    if [[ $SECURITY_VALIDATION_FAILED -eq 1 ]]; then
        log_error "Security validation failed. See output above for details."
        log_error "Log: $SECURITY_VALIDATION_LOG"
        log_error "Re-run: ./install/security/test_security_fixes.sh"
        exit 1
    fi
    log_info "Security validation completed."
else
    log_info "CI E2E: skipping security validation (run_1 not executed)"
fi

log_info "Full log saved to: $LOG_FILE"
