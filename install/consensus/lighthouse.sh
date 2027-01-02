#!/bin/bash

# Lighthouse Consensus Client Installation Script
# Language: Rust
# Lighthouse is a Rust-based Ethereum consensus client developed by Sigma Prime
# Usage: ./lighthouse.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_ROOT" || exit 1
source "$PROJECT_ROOT/exports.sh"
source "$PROJECT_ROOT/lib/common_functions.sh"

# Get script directories
get_script_directories

# Note: This script uses sudo internally for privileged operations

# Start installation
log_installation_start "Lighthouse"

require_fee_recipient || exit 1


# Check system requirements
check_system_requirements 16 1000


# Setup firewall rules for Lighthouse
setup_firewall_rules 9000

# Create Lighthouse directory
LIGHTHOUSE_DIR="$HOME/lighthouse"
ensure_directory "$LIGHTHOUSE_DIR"

cd "$LIGHTHOUSE_DIR" || exit

# Download Lighthouse (use latest release - asset name includes version)
log_info "Fetching latest Lighthouse release..."
LIGHTHOUSE_URL=$(get_github_release_asset_url "sigp/lighthouse" "lighthouse-.*-x86_64-unknown-linux-gnu\.tar\.gz")
if [[ -z "$LIGHTHOUSE_URL" ]]; then
    log_error "Could not fetch Lighthouse release asset URL"
    exit 1
fi

ARCHIVE_FILE="${LIGHTHOUSE_URL##*/}"
log_info "Downloading Lighthouse..."
if ! download_file "$LIGHTHOUSE_URL" "$ARCHIVE_FILE"; then
    log_error "Failed to download Lighthouse"
    exit 1
fi
if ! verify_github_release_asset_digest "$ARCHIVE_FILE" "sigp/lighthouse" "$ARCHIVE_FILE"; then
    rm -f "$ARCHIVE_FILE"
    log_error "Failed to verify Lighthouse release digest"
    exit 1
fi

if ! extract_archive "$ARCHIVE_FILE" "$LIGHTHOUSE_DIR" 0; then
    log_error "Failed to extract Lighthouse archive"
    exit 1
fi
# Binary may be in subdir (e.g. lighthouse-v8.1.0-x86_64-unknown-linux-gnu/) or at root
if [[ -f "$LIGHTHOUSE_DIR/lighthouse" ]]; then
    LIGHTHOUSE_BIN="$LIGHTHOUSE_DIR/lighthouse"
else
    LIGHTHOUSE_SUBDIR=$(find "$LIGHTHOUSE_DIR" -maxdepth 1 -type d -name "lighthouse-*" | head -1)
    if [[ -n "$LIGHTHOUSE_SUBDIR" && -f "$LIGHTHOUSE_SUBDIR/lighthouse" ]]; then
        mv "$LIGHTHOUSE_SUBDIR"/lighthouse "$LIGHTHOUSE_DIR/"
        rmdir "$LIGHTHOUSE_SUBDIR" 2>/dev/null || true
    fi
    LIGHTHOUSE_BIN="$LIGHTHOUSE_DIR/lighthouse"
fi
if [[ ! -f "$LIGHTHOUSE_BIN" ]]; then
    log_error "Lighthouse binary not found after extraction"
    exit 1
fi
chmod +x "$LIGHTHOUSE_BIN"
rm -f "$ARCHIVE_FILE"

# Ensure JWT secret exists (creates dir and file if missing)
ensure_jwt_secret "$HOME/secrets/jwt.hex"

# Create systemd service for beacon node (Environment= for RUST_LOG; ExecStart must be executable path only)
# --http enables REST API on :5052 (required for VC, MEV, E2E health checks)
# Bind the REST API to CONSENSUS_HOST (127.0.0.1 by default), not 0.0.0.0.
BEACON_EXEC_START="$LIGHTHOUSE_BIN bn --checkpoint-sync-url $LIGHTHOUSE_CHECKPOINT_URL --execution-endpoint http://$LH:$ENGINE_PORT --execution-jwt $HOME/secrets/jwt.hex --http --http-address $CONSENSUS_HOST --http-port 5052 --suggested-fee-recipient $FEE_RECIPIENT"

create_systemd_service "cl" "Lighthouse Ethereum Consensus Client (Beacon Node)" "$BEACON_EXEC_START" "$(whoami)" "on-failure" "600" "5" "300" "network-online.target eth1.service" "network-online.target eth1.service"
sudo sed -i "/^\[Service\]/a WorkingDirectory=$LIGHTHOUSE_DIR" /etc/systemd/system/cl.service
sudo sed -i "/^\[Service\]/a Environment=\"RUST_LOG=info\"" /etc/systemd/system/cl.service

# Create systemd service for validator
# --http is required for validator-manager import (VC API on :5062).
# Lighthouse requires explicit opt-in for HTTP over plain transport.
# Store keystore passwords in the secrets dir (one file per pubkey) so the
# Commit-Boost lighthouse loader can unlock keys at $HOME/.lighthouse/mainnet/secrets.
VALIDATOR_EXEC_START="$LIGHTHOUSE_BIN vc --beacon-nodes http://$CONSENSUS_HOST:5052 --http --http-address 127.0.0.1 --http-port 5062 --unencrypted-http-transport --http-store-passwords-in-secrets-dir --suggested-fee-recipient $FEE_RECIPIENT"

create_systemd_service "validator" "Lighthouse Ethereum Validator Client" "$VALIDATOR_EXEC_START" "$(whoami)" "on-failure" "600" "5" "300" "network-online.target cl.service" "network-online.target cl.service"
sudo sed -i "/^\[Service\]/a WorkingDirectory=$LIGHTHOUSE_DIR" /etc/systemd/system/validator.service
sudo sed -i "/^\[Service\]/a Environment=\"RUST_LOG=info\"" /etc/systemd/system/validator.service

enable_and_start_systemd_service "cl"
enable_and_start_systemd_service "validator"

# Show completion information
log_installation_complete "Lighthouse" "cl"

# Display setup information
cat << EOF

=== Lighthouse Setup Information ===
Lighthouse has been installed with the following components:
1. Beacon Node (cl service) - Connects to execution client and other beacon nodes
2. Validator Client (validator service) - Manages validator keys and duties

Next Steps:
1. Import your validator keys into: $LIGHTHOUSE_DIR/
2. Create keystore password files in: $HOME/secrets/
3. Wait for beacon node to sync (validator will start automatically)

Key features:
- REST API available on port 5052
- P2P networking on ports 9000 (TCP) and 9000 (UDP)
- Checkpoint sync enabled for faster initial sync
- MEV-Boost integration ready

Service Management:
- Check status: sudo systemctl status cl && sudo systemctl status validator
- View logs: journalctl -fu cl && journalctl -fu validator
- Restart: sudo systemctl restart cl && sudo systemctl restart validator

For more information, visit: https://lighthouse.sigmaprime.io/
EOF
