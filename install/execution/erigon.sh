#!/bin/bash

# Erigon Execution Client Installation Script
# Language: Go (pre-built binaries from GitHub releases)
# Erigon is a Go-based Ethereum client focused on efficiency and performance
# Usage: ./erigon.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_ROOT" || exit 1
source "$PROJECT_ROOT/exports.sh"
source "$PROJECT_ROOT/lib/common_functions.sh"

# Resolve script and project directories
get_script_directories

# Note: This script uses sudo internally for privileged operations

# Start installation
log_installation_start "Erigon"


# Check system requirements (Erigon recommends >=32GB RAM)
check_system_requirements 32 2000


# Setup firewall rules for Erigon (align with README)
# Public: 30303/30304 TCP+UDP (peering), 42069 TCP+UDP (snap), Caplin 4000/udp, 4001/tcp
# Private (NOT opened here): 8551, 8545, 9090, 9091, 6060, 6061
setup_firewall_rules 30303/tcp 30303/udp 30304/tcp 30304/udp 42069/tcp 42069/udp 4000/udp 4001/tcp

# Create Erigon directory
ERIGON_DIR="$HOME/erigon"
ensure_directory "$ERIGON_DIR"

cd "$ERIGON_DIR" || exit

# Get latest release (pre-built binaries)
log_info "Fetching latest Erigon release..."
LATEST_VERSION=$(get_latest_release "erigontech/erigon")
if [[ -z "$LATEST_VERSION" ]]; then
    log_error "Could not fetch latest Erigon version from GitHub"
    exit 1
fi

# Parse version for download URL (v3.3.7 -> 3.3.7, filename: erigon_v3.3.7_linux_amd64.tar.gz)
VERSION_NUM="${LATEST_VERSION#v}"
DOWNLOAD_URL="https://github.com/erigontech/erigon/releases/download/${LATEST_VERSION}/erigon_v${VERSION_NUM}_linux_amd64.tar.gz"
ARCHIVE_FILE="erigon_v${VERSION_NUM}_linux_amd64.tar.gz"

log_info "Downloading Erigon ${LATEST_VERSION}..."
if ! download_file "$DOWNLOAD_URL" "$ARCHIVE_FILE"; then
    log_error "Failed to download Erigon"
    exit 1
fi

if ! verify_github_release_asset_digest "$ARCHIVE_FILE" "erigontech/erigon" "$ARCHIVE_FILE"; then
    rm -f "$ARCHIVE_FILE"
    log_error "Failed to verify Erigon release digest"
    exit 1
fi

log_info "Extracting Erigon..."
if ! extract_archive "$ARCHIVE_FILE" "$ERIGON_DIR" 0; then
    log_error "Failed to extract Erigon archive"
    exit 1
fi
rm -f "$ARCHIVE_FILE"

# Move binaries from extracted dir to ERIGON_DIR (erigon_v3.3.7_linux_amd64/ -> .)
EXTRACTED_DIR=$(find "$ERIGON_DIR" -maxdepth 1 -type d -name "erigon_*" | head -1)
if [[ -n "$EXTRACTED_DIR" && "$EXTRACTED_DIR" != "$ERIGON_DIR" ]]; then
    mv "$EXTRACTED_DIR"/* "$ERIGON_DIR/"
    rmdir "$EXTRACTED_DIR"
fi

chmod +x "$ERIGON_DIR/erigon"

# Create Erigon configuration (Erigon 3 — snapshots/prune flags changed)
# snapshots removed (no such flag in Erigon 3; snapshot sync is default)
# prune: hrtc -> prune.mode: full (hrtc was Erigon 2 format)
# HTTP JSON-RPC namespaces: mirror the other execution clients (eth,net,web3).
# Override with a comma-separated ERIGON_HTTP_API if a tool needs more.
ERIGON_HTTP_API="${ERIGON_HTTP_API:-eth,net,web3}"
IFS=',' read -ra ERIGON_HTTP_API_LIST <<< "$ERIGON_HTTP_API"
ERIGON_HTTP_API_YAML="["
for _erigon_api in "${ERIGON_HTTP_API_LIST[@]}"; do
    _erigon_api="${_erigon_api//[[:space:]]/}"
    [[ -z "$_erigon_api" ]] && continue
    if [[ ! "$_erigon_api" =~ ^[A-Za-z0-9_]+$ ]]; then
        log_error "Invalid Erigon JSON-RPC namespace in ERIGON_HTTP_API: '$_erigon_api'"
        exit 1
    fi
    ERIGON_HTTP_API_YAML+="\"$_erigon_api\","
done
ERIGON_HTTP_API_YAML="${ERIGON_HTTP_API_YAML%,}]"
unset _erigon_api
if [[ "$ERIGON_HTTP_API_YAML" == "[]" ]]; then
    log_error "ERIGON_HTTP_API must enable at least one JSON-RPC namespace"
    exit 1
fi

log_info "Creating Erigon configuration..."
cat > "$ERIGON_DIR/config.yaml" << EOF
chain: "mainnet"
http: true
http.api: $ERIGON_HTTP_API_YAML
authrpc.jwtsecret: '$HOME/secrets/jwt.hex'
externalcl: true
nat: any
prune.mode: "full"
EOF

# Ensure JWT secret exists
ensure_jwt_secret "$HOME/secrets/jwt.hex"

# Create systemd service
# Explicit authrpc flags ensure Engine API listens on 8551 (config file may not enable it in all Erigon versions)
EXEC_START="$ERIGON_DIR/erigon --config $ERIGON_DIR/config.yaml --externalcl --authrpc.addr ${LH:-127.0.0.1} --authrpc.port ${ENGINE_PORT:-8551} --authrpc.jwtsecret $HOME/secrets/jwt.hex"

create_systemd_service "eth1" "Erigon Ethereum Execution Client" "$EXEC_START" "$(whoami)" "on-failure" "300" "5" "300"

# Enable and start the service
enable_and_start_systemd_service "eth1"

# Show completion information
log_installation_complete "Erigon" "eth1"

# Print integration stages
if [[ -f "$ERIGON_DIR/integration" ]]; then
    log_info "Erigon integration stages:"
    "$ERIGON_DIR/integration" print_stages --chain mainnet --datadir ~/.local/share/erigon 2>/dev/null || true
fi
