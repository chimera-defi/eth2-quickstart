#!/bin/bash

# Commit-Boost Installation Script
# Drop-in replacement for MEV-Boost with modular architecture.
# Speaks the same BuilderAPI on the same port — consensus client configs work unchanged.
# Auto-detects installed consensus client and configures signer with correct key paths.
# Ref: https://commit-boost.github.io/commit-boost-client/

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_ROOT" || exit 1
source "$PROJECT_ROOT/exports.sh"
source "$PROJECT_ROOT/lib/common_functions.sh"
source "$PROJECT_ROOT/install/mev/mev_builder_common.sh"

get_script_directories

log_installation_start "Commit-Boost"

check_system_requirements 8 1000

# Stop MEV-Boost if running (mutually exclusive)
if systemctl is-active --quiet mev 2>/dev/null; then
    log_warn "Stopping MEV-Boost (mutually exclusive with Commit-Boost)"
    sudo systemctl stop mev
    sudo systemctl disable mev 2>/dev/null || true
fi

setup_firewall_rules "$COMMIT_BOOST_PORT"

COMMIT_BOOST_DIR="$HOME/commit-boost"
ensure_directory "$COMMIT_BOOST_DIR"
cd "$COMMIT_BOOST_DIR" || exit

# Get latest release
log_info "Fetching latest Commit-Boost release..."
LATEST_VERSION=$(get_latest_release "Commit-Boost/commit-boost-client")
if [[ -z "$LATEST_VERSION" ]]; then
    log_error "Could not fetch latest Commit-Boost version from GitHub"
    exit 1
fi
log_info "Latest version: $LATEST_VERSION"

# Detect architecture used by upstream release artifacts
ARCH=$(uname -m)
case "$ARCH" in
    x86_64|amd64)
        COMMIT_BOOST_ARCH="linux_x86-64"
        ;;
    aarch64|arm64)
        COMMIT_BOOST_ARCH="linux_arm64"
        ;;
    *)
        log_error "Unsupported architecture for Commit-Boost prebuilt binaries: $ARCH"
        log_error "Supported architectures: x86_64, arm64"
        exit 1
        ;;
esac
log_info "Using Commit-Boost artifact architecture: $COMMIT_BOOST_ARCH"

# Download Commit-Boost.
#
# Upstream consolidated its release artifacts at v0.10.0 (2026-08-10). Releases up to
# v0.9.7-rc1 shipped separate commit-boost-cli / commit-boost-pbs / commit-boost-signer
# tarballs; from v0.10.0-rc1 onward there is a single
#   commit-boost-<version>-<arch>.tar.gz
# containing one multi-command `commit-boost` binary whose subcommands are `pbs`,
# `signer` and `init`. The old per-service URLs now 404, so this installer downloaded
# nothing and failed for every user until this was fixed.
log_info "Downloading Commit-Boost..."
COMMIT_BOOST_ASSET="commit-boost-${LATEST_VERSION}-${COMMIT_BOOST_ARCH}.tar.gz"
COMMIT_BOOST_URL="https://github.com/Commit-Boost/commit-boost-client/releases/download/${LATEST_VERSION}/${COMMIT_BOOST_ASSET}"
if ! download_file "$COMMIT_BOOST_URL" "commit-boost.tar.gz"; then
    log_error "Failed to download Commit-Boost"
    exit 1
fi

# Upstream publishes no checksum manifest (only per-asset sigstore bundles), so
# verify the archive against the sha256 digest GitHub publishes for the release
# asset before extracting.
if ! verify_github_release_asset_digest "commit-boost.tar.gz" "Commit-Boost/commit-boost-client" "$COMMIT_BOOST_ASSET"; then
    log_error "Refusing to extract unverified Commit-Boost archive"
    rm -f commit-boost.tar.gz
    exit 1
fi

# Extract the binary from the tarball
log_info "Extracting Commit-Boost binary..."
if ! extract_archive "commit-boost.tar.gz" "$COMMIT_BOOST_DIR" 0; then
    log_error "Failed to extract Commit-Boost archive"
    exit 1
fi
rm -f commit-boost.tar.gz
chmod +x commit-boost

# Verify the binary exists
if [[ ! -f "$COMMIT_BOOST_DIR/commit-boost" ]]; then
    log_error "commit-boost binary not found after extraction"
    exit 1
fi

ensure_jwt_secret "$HOME/secrets/jwt.hex"

# The signer exits at startup when CB_SIGNER_ADMIN_JWT is unset (upstream marks
# it required: it is the HMAC secret behind admin JWTs for /reload and
# /revoke_jwt). Generate it once into a 0600 EnvironmentFile rather than
# inlining the secret in the world-readable unit file.
CB_SIGNER_ENV_FILE="$HOME/secrets/commit-boost-signer.env"
ensure_secret_env_var "$CB_SIGNER_ENV_FILE" "CB_SIGNER_ADMIN_JWT"

# Detect consensus client and validator key paths for signer auto-configuration.
# Checks the cl.service ExecStart to determine which client is installed, then
# maps to the correct Commit-Boost keystore format and paths.
detect_signer_config() {
    local cl_exec=""
    # Prefer querying systemd for the live unit command to avoid brittle path checks.
    cl_exec=$(systemctl show -p ExecStart --value cl 2>/dev/null || true)
    if [[ -z "$cl_exec" ]] && [[ -f /etc/systemd/system/cl.service ]]; then
        # Fallback for environments where systemctl metadata is unavailable.
        cl_exec=$(grep '^ExecStart=' /etc/systemd/system/cl.service | sed 's/^ExecStart=//' || true)
    fi

    local format="" keys_path="" secrets_path=""

    if echo "$cl_exec" | grep -q "prysm" || [[ -d "$HOME/prysm" ]]; then
        format="prysm"
        keys_path="$HOME/.eth2validators/prysm-wallet-v2/direct/accounts/all-accounts.keystore.json"
        secrets_path="$HOME/secrets/pass.txt"
    elif echo "$cl_exec" | grep -q "lighthouse" || [[ -d "$HOME/lighthouse" ]]; then
        format="lighthouse"
        keys_path="$HOME/.lighthouse/mainnet/validators"
        secrets_path="$HOME/.lighthouse/mainnet/secrets"
    elif echo "$cl_exec" | grep -q "teku" || [[ -d "$HOME/teku" ]]; then
        format="teku"
        keys_path="$HOME/.local/share/teku/validator/keys"
        secrets_path="$HOME/.local/share/teku/validator/passwords"
    elif echo "$cl_exec" | grep -q "nimbus" || [[ -d "$HOME/nimbus" ]]; then
        format="nimbus"
        keys_path="$HOME/.local/share/nimbus/validators"
        secrets_path="$HOME/.local/share/nimbus/validators/secrets"
    elif echo "$cl_exec" | grep -q "lodestar" || [[ -d "$HOME/lodestar" ]]; then
        format="lodestar"
        keys_path="$HOME/.local/share/lodestar/validator/keystores"
        secrets_path="$HOME/.local/share/lodestar/validator/secrets"
    elif echo "$cl_exec" | grep -q "grandine" || [[ -d "$HOME/grandine" ]]; then
        format="lighthouse"
        keys_path="$HOME/.local/share/grandine/validators"
        secrets_path="$HOME/.local/share/grandine/validators/secrets"
    fi

    if [[ -n "$format" ]]; then
        echo "$format|$keys_path|$secrets_path"
    fi
}

SIGNER_DETECTED=$(detect_signer_config)
SIGNER_FORMAT="" SIGNER_KEYS="" SIGNER_SECRETS="" SIGNER_READY=false
if [[ -n "$SIGNER_DETECTED" ]]; then
    IFS='|' read -r SIGNER_FORMAT SIGNER_KEYS SIGNER_SECRETS <<< "$SIGNER_DETECTED"
    log_info "Detected consensus client: $SIGNER_FORMAT"
    log_info "Validator keys path: $SIGNER_KEYS"
    keys_ready=false
    secrets_ready=false
    # For file-based keystores (prysm: single keystore file), check file existence.
    # For directory-based keystores (lighthouse, teku, lodestar, nimbus), check for
    # actual *.json keystore files — the directory is created by the VC at startup
    # even when no keys have been imported, so -e on a directory gives a false positive.
    if [[ -f "$SIGNER_KEYS" ]] || { [[ -d "$SIGNER_KEYS" ]] && find "$SIGNER_KEYS" -name "*.json" -maxdepth 3 2>/dev/null | grep -q .; }; then
        keys_ready=true
    fi
    # Secrets path can be a single file (e.g. prysm pass.txt) or a directory.
    if [[ -f "$SIGNER_SECRETS" ]] || [[ -d "$SIGNER_SECRETS" ]]; then
        secrets_ready=true
    fi
    if [[ "$keys_ready" == "true" && "$secrets_ready" == "true" ]]; then
        SIGNER_READY=true
        log_info "Validator keys and secrets found — signer loader configured"
    else
        [[ "$keys_ready" != "true" ]] && log_warn "Validator keys not yet imported at $SIGNER_KEYS"
        [[ "$secrets_ready" != "true" ]] && log_warn "Validator secrets not found at $SIGNER_SECRETS"
        log_warn "Signer is pre-configured; import keys before starting it"
    fi
else
    log_warn "No consensus client detected — signer config requires manual setup"
fi

# Generate configuration
CONFIG_DIR="$COMMIT_BOOST_DIR/config"
ensure_directory "$CONFIG_DIR"
ensure_directory "$COMMIT_BOOST_DIR/logs"

# relay_check = true — verify relays are live before validators connect (no skip in Docker)
RELAY_CHECK="true"

RELAY_TOML=""
IFS=',' read -ra RELAY_ARRAY <<< "$MEV_RELAYS"
for relay in "${RELAY_ARRAY[@]}"; do
    relay="$(echo "$relay" | xargs)"
    [[ -z "$relay" ]] && continue
    RELAY_TOML+=$'\n'"[[relays]]"$'\n'"url = \"$relay\""$'\n'
done

# Build signer TOML block — active if client detected, commented-out otherwise
SIGNER_TOML=""
if [[ -n "$SIGNER_FORMAT" ]]; then
    SIGNER_TOML="
[signer]
port = $COMMIT_BOOST_SIGNER_PORT
host = \"$COMMIT_BOOST_HOST\"

[signer.local.loader]
format = \"$SIGNER_FORMAT\"
keys_path = \"$SIGNER_KEYS\"
secrets_path = \"$SIGNER_SECRETS\"
"
else
    SIGNER_TOML="
# Signer module — configure after installing a consensus client and importing validator keys.
# Supported keystore formats: lighthouse, prysm, teku, lodestar, nimbus
# See: https://commit-boost.github.io/commit-boost-client/get_started/configuration/#signer-module
#
# [signer]
# port = $COMMIT_BOOST_SIGNER_PORT
# host = \"$COMMIT_BOOST_HOST\"
# [signer.local.loader]
# format = \"lighthouse\"
# keys_path = \"/path/to/validator/keys\"
# secrets_path = \"/path/to/validator/secrets\"
"
fi

cat > "$CONFIG_DIR/cb-config.toml" << EOF
# Commit-Boost Configuration — generated $(date +%Y-%m-%d)
# Docs: https://commit-boost.github.io/commit-boost-client/get_started/configuration/
# Schema: chain, [pbs], [[relays]], [signer], [metrics], [logs.*]

chain = "Mainnet"

[pbs]
port = $COMMIT_BOOST_PORT
host = "$COMMIT_BOOST_HOST"
relay_check = $RELAY_CHECK
timeout_get_header_ms = $MEVGETHEADERT
timeout_get_payload_ms = $MEVGETPAYLOADT
timeout_register_validator_ms = $MEVREGVALT
min_bid_eth = $MIN_BID
late_in_slot_time_ms = 2000
skip_sigverify = false
${RELAY_TOML}${SIGNER_TOML}
[metrics]
enabled = true
host = "$COMMIT_BOOST_HOST"
start_port = $COMMIT_BOOST_METRICS_PORT

[logs.stdout]
enabled = true
level = "info"
color = true

[logs.file]
enabled = true
level = "debug"
dir_path = "$COMMIT_BOOST_DIR/logs"
max_files = 30
EOF

log_info "Configuration: $CONFIG_DIR/cb-config.toml"

# Create systemd services (CB_CONFIG env var required for binary mode).
# One binary, two services: the consolidated v0.10.0+ binary selects the service via a
# `pbs` / `signer` subcommand, so the two-unit layout and port split are unchanged.
PBS_EXEC_START="$COMMIT_BOOST_DIR/commit-boost pbs"
create_systemd_service "commit-boost-pbs" "Commit-Boost PBS (MEV Sidecar)" "$PBS_EXEC_START" "$(whoami)" "always" "600" "5" "300"
sudo sed -i '/^\[Service\]/a Environment="CB_CONFIG='"$CONFIG_DIR"'/cb-config.toml"' /etc/systemd/system/commit-boost-pbs.service

SIGNER_EXEC_START="$COMMIT_BOOST_DIR/commit-boost signer"
create_systemd_service "commit-boost-signer" "Commit-Boost Signer" "$SIGNER_EXEC_START" "$(whoami)" "always" "600" "5" "300"
sudo sed -i '/^\[Service\]/a Environment="CB_CONFIG='"$CONFIG_DIR"'/cb-config.toml"' /etc/systemd/system/commit-boost-signer.service
sudo sed -i '/^\[Service\]/a EnvironmentFile='"$CB_SIGNER_ENV_FILE" /etc/systemd/system/commit-boost-signer.service

# Commit-Boost v0.10+ expects CB_JWTS to hold each module's JWT secret itself
# (a comma-separated <MODULE_ID>=<JWT_SECRET> list), not a path, and the unit
# file is world-readable: keep the module secret in its own user-private
# EnvironmentFile next to the admin secret.
SIGNER_JWTS_ENV_FILE="$HOME/secrets/commit-boost-signer-jwts.env"
if [[ -L "$SIGNER_JWTS_ENV_FILE" ]]; then
    log_error "Refusing to use a symlink as secret file: $SIGNER_JWTS_ENV_FILE"
    exit 1
fi
if [[ -e "$SIGNER_JWTS_ENV_FILE" && ! -f "$SIGNER_JWTS_ENV_FILE" ]]; then
    log_error "Refusing to use a non-regular file as secret file: $SIGNER_JWTS_ENV_FILE"
    exit 1
fi
# A traced run (bash -x) would print the secret.
xtrace_was_on=false
case $- in *x*) xtrace_was_on=true ;; esac
{ set +x; } 2>/dev/null
jwt_secret="$(tr -d '\r\n' < "$HOME/secrets/jwt.hex" 2>/dev/null || true)"
if [[ -n "$jwt_secret" ]]; then
    if ! ( umask 077 && printf 'CB_JWTS=ETHGAS_COMMIT=%s\n' "$jwt_secret" > "$SIGNER_JWTS_ENV_FILE" ); then
        log_error "Failed to write secret file: $SIGNER_JWTS_ENV_FILE"
        exit 1
    fi
    if ! chmod 600 "$SIGNER_JWTS_ENV_FILE"; then
        log_error "Failed to secure secret file: $SIGNER_JWTS_ENV_FILE"
        exit 1
    fi
    sudo sed -i '/^\[Service\]/a EnvironmentFile='"$SIGNER_JWTS_ENV_FILE" /etc/systemd/system/commit-boost-signer.service
fi
unset jwt_secret
if [[ "$xtrace_was_on" == true ]]; then set -x; fi

# PBS: start immediately (drop-in replacement for MEV-Boost)
enable_and_start_systemd_service "commit-boost-pbs"

# Signer: registered but never started here. The generated config has no
# [[modules]] entry, and the signer exits at startup without one (it would
# restart-loop under systemd).
sudo systemctl stop commit-boost-signer 2>/dev/null || true
sudo systemctl disable commit-boost-signer 2>/dev/null || true
sudo systemctl reset-failed commit-boost-signer 2>/dev/null || true
sudo systemctl daemon-reload 2>/dev/null || true

patch_consensus_mev_builder

# Show completion information
log_installation_complete "Commit-Boost" "commit-boost-pbs" "$CONFIG_DIR/cb-config.toml" "$COMMIT_BOOST_DIR"

echo ""
log_info "Commit-Boost ${LATEST_VERSION} is running on $COMMIT_BOOST_HOST:$COMMIT_BOOST_PORT"
log_info "Your consensus client already points here via \$MEV_HOST:\$MEV_PORT — no config changes needed."

echo ""
log_warn "Signer installed but NOT started: it needs at least one [[modules]] entry (and its secret in CB_JWTS)."
if [[ -z "$SIGNER_FORMAT" ]]; then
    log_warn "No consensus client detected — also add a [signer] section."
elif [[ "$SIGNER_READY" != "true" ]]; then
    log_warn "Also import validator keys into $SIGNER_KEYS first."
fi
log_warn "Edit $CONFIG_DIR/cb-config.toml, then:"
log_warn "  sudo systemctl enable --now commit-boost-signer"
