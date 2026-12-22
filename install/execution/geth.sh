#!/bin/bash

# Geth Installation Script
# Language: Go
# Installs and configures Geth Ethereum execution client
# Usage: ./geth.sh
# Requirements: Ubuntu 20.04+, 16GB+ RAM, 2TB+ storage

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_ROOT" || exit 1
source "$PROJECT_ROOT/exports.sh"
source "$PROJECT_ROOT/lib/common_functions.sh"

# Get script directories
get_script_directories

log_installation_start "Geth"


# Installs and sets up geth as a systemctl service according to :
# https://www.coincashew.com/coins/overview-eth/guide-or-how-to-setup-a-validator-on-eth2-mainnet/part-i-installation/installing-execution-client


# Check system requirements
check_system_requirements 16 2000

# Setup firewall rules for Geth
setup_firewall_rules 30303 8545 8546 8551

# Add Ethereum PPA and install geth
log_info "Adding Ethereum PPA repository..."
if ! add_ppa_repository "ppa:ethereum/ethereum"; then
    log_error "Failed to add Ethereum PPA repository"
    exit 1
fi

log_info "Installing Geth from Ethereum PPA..."
if ! install_dependencies ethereum; then
    log_error "Failed to install Geth (ethereum package)"
    exit 1
fi

if ! command -v geth &>/dev/null; then
    log_error "Geth binary not found after installation"
    exit 1
fi
log_info "Geth installed: $(geth version </dev/null 2>&1 | head -1)"

export GETH_CMD="/usr/bin/geth --cache=$GETH_CACHE --syncmode snap \
--http --http.addr $LH --http.corsdomain \"$GETH_HTTP_CORS_DOMAINS\" --http.vhosts=\"$GETH_HTTP_VHOSTS\" --http.api=\"eth,net,web3\" \
--ws --ws.addr $LH --ws.origins \"$GETH_WS_ORIGINS\" --ws.api=\"web3,eth,net\" \
--authrpc.addr $LH --authrpc.port $ENGINE_PORT --authrpc.jwtsecret=$HOME/secrets/jwt.hex \
--history.chain postmerge \
--maxpeers 50 --txpool.globalslots 10000 --txpool.globalqueue 5000 \
--metrics --metrics.addr $LH --metrics.port $METRICS_PORT"
# --miner.etherbase/extradata removed: post-merge geth 1.14+ no longer has a
# built-in miner; fee recipient is set by the consensus client (MEV / vanilla).
# --history.chain postmerge: don't keep pre-merge block bodies/receipts in the
# ancient freezer (saves ~500-800G on a staking node). To reclaim space on an
# already-synced node, run clean_geth_history.sh. See docs/GETH_DISK_PRUNE.md.
# --http.api / --ws.api: no spaces after commas (systemd ExecStart splits on spaces).


ensure_directory "$HOME/secrets"
chmod 700 "$HOME/secrets"
ensure_jwt_secret "$HOME/secrets/jwt.hex"

# Create systemd service using common function
create_systemd_service "eth1" "Geth Ethereum Execution Client" "$GETH_CMD" "$(whoami)" "on-failure" "300" "5" "300"

# Enable and start the service
enable_and_start_systemd_service "eth1"

# Show completion information
log_installation_complete "Geth" "eth1"
