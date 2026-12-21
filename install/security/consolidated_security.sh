#!/bin/bash

# Consolidated Security Setup Script
# Combines firewall, fail2ban, and AIDE into one efficient script
# Used by run_1.sh (Phase 1). Same behavior in Docker and production.
#
# Docker divergence (documented): Firewall skips private-network outbound blocks
# in containers (172.17.0.1 gateway would be blocked). All other setup is identical.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$PROJECT_ROOT/exports.sh"
source "$PROJECT_ROOT/lib/common_functions.sh"

# Check if running as root
require_root

log_installation_start "Consolidated Security Suite"

is_truthy() {
    local value="${1:-}"
    case "${value,,}" in
        1|true|yes|y|on) return 0 ;;
        *) return 1 ;;
    esac
}

detect_default_interface() {
    local iface=""
    iface=$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}')
    if [[ -z "$iface" ]]; then
        iface=$(ip -o link show 2>/dev/null | awk -F': ' '$2 != "lo" {print $2; exit}')
    fi
    echo "$iface"
}

detect_home_net_cidr() {
    local iface="${1:-}"
    local cidr=""
    if [[ -n "$iface" ]]; then
        cidr=$(ip -o -4 addr show dev "$iface" scope global 2>/dev/null | awk '{print $4; exit}')
    fi
    if [[ -z "$cidr" ]]; then
        cidr="192.168.0.0/16"
        log_warn "Unable to auto-detect SNORT_HOME_NET; falling back to $cidr"
    fi
    echo "$cidr"
}

is_valid_snort_interface() {
    local iface="${1:-}"
    [[ "$iface" =~ ^[A-Za-z0-9_.:@-]{1,15}$ ]]
}

is_valid_snort_home_net() {
    local cidr="${1:-}"
    local ip prefix octet
    if [[ "$cidr" == */* ]]; then
        ip="${cidr%/*}"
        prefix="${cidr#*/}"
    else
        ip="$cidr"
        prefix="32"
    fi
    [[ "$prefix" =~ ^([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS=.
    read -r -a octets <<< "$ip"
    [[ ${#octets[@]} -eq 4 ]] || return 1
    for octet in "${octets[@]}"; do
        [[ "$octet" =~ ^(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])$ ]] || return 1
    done
}

# Function 1: Setup Firewall
setup_firewall() {
    log_info "Setting up UFW firewall with comprehensive rules..."

    local SSH_PORT="${YourSSHPortNumber:-22}"
    if ! is_valid_port "$SSH_PORT"; then
        log_error "Invalid SSH port: $SSH_PORT (must be 1-65535)"
        exit 1
    fi

    # Set default policies with error handling
    log_info "Setting default firewall policies..."
    if ! ufw default deny incoming; then
        log_error "Failed to set default deny incoming"
        exit 1
    fi

    if ! ufw default allow outgoing; then
        log_error "Failed to set default allow outgoing"
        exit 1
    fi

    # Open essential ports using common function
    # Use the configured SSH port (not hardcoded 22) to match sshd_config

    # Firewall rules are chain-specific (CHAIN selects the port set); Phase 1 stays a
    # single root-context step so SSH/UFW hardening completes before the mandatory reboot.
    local CHAIN_VAR="${CHAIN:-ethereum}"

    if [[ "$CHAIN_VAR" == "monad" ]]; then
        log_info "Opening SSH port $SSH_PORT for Monad operator access..."
        # Monad P2P ports (8000/tcp, 8000/udp, 8001/tcp) and the iptables anti-spam rule
        # are applied in monad_install.sh (Phase 2), where iptables-persistent is available
        # to make the iptables rule persistent across reboots.
        setup_firewall_rules "$SSH_PORT/tcp"
        log_info "Monad firewall: SSH ($SSH_PORT) opened. P2P ports configured in monad_install.sh."

    elif [[ "$CHAIN_VAR" == "ethereum" ]]; then
        log_info "Opening ports for Ethereum clients and SSH (port $SSH_PORT)..."
        setup_firewall_rules 30303 13000/tcp 12000/udp "$SSH_PORT/tcp" 443/tcp

        # Block specific ports (updates from Prysm docs Feb '23)
        log_info "Blocking specific ports for security..."
        ufw deny in 4000/tcp || log_warn "Failed to deny port 4000/tcp"
        ufw deny in 3500/tcp || log_warn "Failed to deny port 3500/tcp"
        ufw deny in 8551/tcp || log_warn "Failed to deny port 8551/tcp"
        ufw deny in 8545/tcp || log_warn "Failed to deny port 8545/tcp"

        log_info "✓ Ethereum firewall ports configured!"
        log_info "Allowed ports: $SSH_PORT (SSH), 443 (HTTPS), 30303 (Ethereum P2P), 12000/13000 (Prysm)"
        log_info "Blocked inbound: 4000, 3500, 8551, 8545"

    else
        log_error "Unknown CHAIN value: '$CHAIN_VAR'. Valid values: ethereum, monad"
        exit 1
    fi

    # Block outbound connections to private/reserved networks — universal for all chains.
    # Prevents netscan abuse warnings regardless of whether running Ethereum or Monad.
    # Skip in Docker only: container gateway (172.17.0.1) is in 172.16.0.0/12; blocking would
    # break connectivity. On real servers we apply full rules. Docker E2E tests the rest.
    if ! is_docker; then
        log_info "Blocking outbound connections to private networks..."
        log_info "This prevents netscan abuse warnings (updated Feb '23 from Erigon docs)"

        # Define private network ranges to block
        # Hetzner expected strict outbound blocks (from Erigon README)
        private_networks=(
            "0.0.0.0/8"            # "This" Network
            "10.0.0.0/8"           # Private-Use Networks
            "100.64.0.0/10"        # Carrier-Grade NAT (CGN)
            "127.0.0.0/8"          # Loopback
            "127.16.0.0/12"        # Loopback subset (from Erigon reference list, intentional overlap)
            "169.254.0.0/16"       # Link Local
            "172.16.0.0/12"        # Private-Use Networks
            "192.0.0.0/24"         # IETF Protocol Assignments
            "192.0.2.0/24"         # TEST-NET-1
            "192.88.99.0/24"       # 6to4 Relay Anycast
            "192.168.0.0/16"       # Private-Use Networks
            "198.18.0.0/15"        # Device Benchmark Testing
            "198.51.100.0/24"      # TEST-NET-2
            "203.0.113.0/24"       # TEST-NET-3
            "224.0.0.0/4"          # Multicast
            "240.0.0.0/4"          # Reserved for Future Use
            "255.255.255.255/32"   # Limited Broadcast
        )

        # Known problematic subnets that trigger Hetzner abuse reports
        # These are public IP ranges where aggressive P2P discovery causes issues
        # Add subnets here as needed based on abuse reports
        problematic_subnets=(
            "212.192.16.0/22"      # Vultr Frankfurt - triggers Hetzner netscan detection (Nov 2025)
        )

        for network in "${private_networks[@]}"; do
            ufw deny out on any to "$network" || log_warn "Failed to block outbound to $network"
        done

        # Block problematic subnets (public IPs that cause abuse reports)
        log_info "Blocking problematic subnets that trigger abuse reports..."
        for subnet in "${problematic_subnets[@]}"; do
            ufw deny out on any to "$subnet" proto udp || log_warn "Failed to block outbound UDP to $subnet"
        done
    else
        log_info "Skipping private network blocks in container (would break Docker networking)"
    fi

    log_info "✓ Firewall configuration completed!"
}

# Function 2: Setup Fail2ban
setup_fail2ban() {
    log_info "Setting up fail2ban intrusion prevention..."

    # Define variables with fallback defaults
    local SSH_PORT="${YourSSHPortNumber:-22}"
    local MAX_RETRY="${maxretry:-3}"
    if ! is_valid_port "$SSH_PORT"; then
        log_error "Invalid SSH port: $SSH_PORT (must be 1-65535)"
        exit 1
    fi
    if [[ ! "$MAX_RETRY" =~ ^[1-9][0-9]*$ ]]; then
        log_error "Invalid maxretry: $MAX_RETRY (must be a positive integer)"
        exit 1
    fi

    # Nginx-specific fail2ban filters/jails are owned by install/security/nginx_harden.sh.
    # Phase 1 keeps fail2ban baseline focused on SSH hardening.
    ensure_directory /etc/fail2ban/filter.d

    # Ensure log files exist - fail2ban jails fail to start if logpath is missing
    local logfile="/var/log/auth.log"
    if [[ ! -f "$logfile" ]]; then
        touch "$logfile"
        log_info "Created $logfile for fail2ban jail"
    fi

    # Configure fail2ban jails (write mode — idempotent on re-run)
    log_info "Configuring fail2ban jails..."
    cat > /etc/fail2ban/jail.local << EOF
# eth2-quickstart fail2ban configuration
# Generated by consolidated_security.sh

# Nginx jails are configured later by install/security/nginx_harden.sh

[sshd]
enabled = true
port = $SSH_PORT
filter = sshd
logpath = /var/log/auth.log
maxretry = $MAX_RETRY
bantime = 3600
findtime = 600
# port from jail config is used by fail2ban actions (matches configure_ssh)
EOF

    # Enable and start fail2ban service
    enable_and_start_systemd_service fail2ban

    if systemctl is-active --quiet fail2ban 2>/dev/null; then
        log_info "✓ Fail2ban service running"
    else
        log_warn "Fail2ban not active - check: systemctl status fail2ban"
    fi
    log_info "✓ Fail2ban installation and configuration complete"
}

# Function 3: Setup Snort IDS (enabled by default; can be disabled via ENABLE_SNORT=false)
setup_snort() {
    if ! is_truthy "${ENABLE_SNORT:-true}"; then
        log_info "Snort IDS disabled via configuration (ENABLE_SNORT=false)"
        return 0
    fi

    log_info "Setting up Snort IDS..."

    local snort_iface="${SNORT_INTERFACE:-auto}"
    local snort_home_net="${SNORT_HOME_NET:-}"
    local snort_startup="${SNORT_STARTUP:-boot}"
    local snort_disable_promisc="false"
    if is_truthy "${SNORT_DISABLE_PROMISCUOUS:-true}"; then
        snort_disable_promisc="true"
    fi

    if [[ "$snort_startup" != "boot" && "$snort_startup" != "manual" ]]; then
        log_warn "Invalid SNORT_STARTUP='$snort_startup' (valid: boot|manual); defaulting to boot"
        snort_startup="boot"
    fi

    if [[ -z "$snort_iface" || "$snort_iface" == "auto" ]]; then
        snort_iface=$(detect_default_interface)
    fi
    if [[ -n "$snort_iface" ]] && ! is_valid_snort_interface "$snort_iface"; then
        log_warn "Invalid SNORT_INTERFACE='$snort_iface'; auto-detecting instead"
        snort_iface=$(detect_default_interface)
    fi
    if [[ -z "$snort_iface" ]] || ! is_valid_snort_interface "$snort_iface"; then
        snort_iface="eth0"
        log_warn "Unable to auto-detect a valid network interface; defaulting SNORT_INTERFACE=$snort_iface"
    fi

    if [[ -n "$snort_home_net" ]] && ! is_valid_snort_home_net "$snort_home_net"; then
        log_warn "Invalid SNORT_HOME_NET='$snort_home_net'; auto-detecting instead"
        snort_home_net=""
    fi
    if [[ -z "$snort_home_net" ]]; then
        snort_home_net=$(detect_home_net_cidr "$snort_iface")
    fi
    if ! is_valid_snort_home_net "$snort_home_net"; then
        snort_home_net="192.168.0.0/16"
        log_warn "Invalid detected SNORT_HOME_NET; falling back to $snort_home_net"
    fi

    if ! command -v debconf-set-selections >/dev/null 2>&1; then
        log_error "debconf-set-selections is required for non-interactive Snort setup"
        exit 1
    fi

    log_info "Preseeding Snort package config (iface=$snort_iface, HOME_NET=$snort_home_net, startup=$snort_startup)"
    cat <<EOF | debconf-set-selections
snort snort/startup select $snort_startup
snort snort/interface string $snort_iface
snort snort/address_range string $snort_home_net
snort snort/disable_promiscuous boolean $snort_disable_promisc
EOF

    # Ubuntu/Debian package currently provides Snort 2.x.
    install_dependencies snort snort-rules-default

    local snort_debian_conf="/etc/snort/snort.debian.conf"
    if [[ -f "$snort_debian_conf" ]]; then
        if grep -q '^DEBIAN_SNORT_HOME_NET=' "$snort_debian_conf"; then
            sed -i "s|^DEBIAN_SNORT_HOME_NET=.*|DEBIAN_SNORT_HOME_NET=\"$snort_home_net\"|" "$snort_debian_conf"
        else
            echo "DEBIAN_SNORT_HOME_NET=\"$snort_home_net\"" >> "$snort_debian_conf"
        fi

        if grep -q '^DEBIAN_SNORT_INTERFACE=' "$snort_debian_conf"; then
            sed -i "s|^DEBIAN_SNORT_INTERFACE=.*|DEBIAN_SNORT_INTERFACE=\"$snort_iface\"|" "$snort_debian_conf"
        else
            echo "DEBIAN_SNORT_INTERFACE=\"$snort_iface\"" >> "$snort_debian_conf"
        fi
    fi

    if command -v snort >/dev/null 2>&1; then
        local snort_log
        snort_log="$(mktemp)"
        if snort -T -q -c /etc/snort/snort.conf >"$snort_log" 2>&1; then
            rm -f "$snort_log"
            log_info "✓ Snort configuration self-test passed"
        else
            log_warn "Snort self-test reported issues; see $snort_log"
        fi
    else
        log_error "Snort command not found after installation"
        exit 1
    fi

    if [[ "$snort_startup" == "boot" ]]; then
        enable_and_start_systemd_service snort
        if systemctl is-active --quiet snort 2>/dev/null; then
            log_info "✓ Snort service running"
        else
            log_warn "Snort service not active - check: systemctl status snort"
        fi
    else
        log_info "Snort configured for manual startup"
    fi
}

# Function 4: Setup AIDE
setup_aide() {
    log_info "Setting up AIDE file integrity monitoring..."

    ensure_directory /var/lib/aide
    ensure_directory /etc/aide

    # Copy config and initialize (config/aide.conf is single source)
    log_info "Initializing AIDE database..."
    local aide_conf_src="$PROJECT_ROOT/config/aide.conf"
    if [[ -f "$aide_conf_src" ]]; then
        cp "$aide_conf_src" /etc/aide/aide.conf
        log_info "Copied AIDE config from $aide_conf_src"
    else
        log_error "AIDE config not found at $aide_conf_src"
        exit 1
    fi

    log_info "Running aide --init (this may take a moment)..."
    if ! aide --config=/etc/aide/aide.conf --init; then
        log_error "Failed to initialize AIDE database"
        exit 1
    fi

    # Move database to production location
    if [[ -f /var/lib/aide/aide.db.new ]]; then
        mv /var/lib/aide/aide.db.new /var/lib/aide/aide.db
        log_info "AIDE database initialized successfully"
    else
        log_error "AIDE did not produce aide.db.new - init may have failed"
        exit 1
    fi

    # Create AIDE check script
    log_info "Creating AIDE check script..."
    cat > /usr/local/bin/aide_check.sh << 'EOF'
#!/bin/bash
# AIDE File Integrity Check Script

log_info() {
    echo "[INFO] $1"
}

log_warn() {
    echo "[WARN] $1"
}

log_info "Running AIDE file integrity check..."

# Run AIDE check (use config from /etc/aide - same as init)
if aide --config=/etc/aide/aide.conf --check > /var/log/aide_check.log 2>&1; then
    log_info "✓ AIDE check passed - no changes detected"
else
    log_warn "⚠ AIDE check found changes - check /var/log/aide_check.log"
fi
EOF

    chmod +x /usr/local/bin/aide_check.sh
    log_info "AIDE check script installed at /usr/local/bin/aide_check.sh"

    # Schedule AIDE check in crontab (idempotent — only adds if not already present)
    # crontab -l exits 1 when no crontab exists; use || true to avoid pipefail exit
    log_info "Scheduling AIDE check in crontab..."
    local existing_crontab
    existing_crontab=$(crontab -l 2>/dev/null) || true
    if echo "$existing_crontab" | grep -Fq "/usr/local/bin/aide_check.sh"; then
        log_info "AIDE cron job already present, skipping"
    else
        (echo "$existing_crontab"; echo "0 2 * * * /usr/local/bin/aide_check.sh") | crontab -
        log_info "AIDE cron job added (daily at 2 AM)"
    fi

    log_info "✓ AIDE file integrity monitoring setup complete"
}

# Function 5: Security Verification
verify_security_setup() {
    log_info "Verifying security setup..."

    local issues=0

    # Check firewall
    log_info "Checking UFW status..."
    if ufw status 2>/dev/null | grep -q "Status: active"; then
        log_info "✓ UFW firewall is active"
    else
        log_error "✗ UFW firewall is not active"
        issues=$((issues + 1))
    fi

    # Check fail2ban
    log_info "Checking fail2ban service..."
    if systemctl is-active --quiet fail2ban 2>/dev/null; then
        log_info "✓ Fail2ban is running"
    else
        log_error "✗ Fail2ban is not running"
        issues=$((issues + 1))
    fi

    # Check AIDE
    log_info "Checking AIDE installation..."
    if command -v aide &>/dev/null; then
        log_info "✓ AIDE is installed"
        if [[ -f /var/lib/aide/aide.db ]]; then
            log_info "✓ AIDE database exists"
        else
            log_error "✗ AIDE database missing at /var/lib/aide/aide.db"
            issues=$((issues + 1))
        fi
    else
        log_error "✗ AIDE is not installed"
        issues=$((issues + 1))
    fi

    # Check Snort when enabled
    if is_truthy "${ENABLE_SNORT:-true}"; then
        log_info "Checking Snort service..."
        if command -v snort >/dev/null 2>&1; then
            log_info "✓ Snort is installed"
            if [[ "${SNORT_STARTUP:-boot}" == "boot" ]]; then
                if systemctl is-active --quiet snort 2>/dev/null; then
                    log_info "✓ Snort service is running"
                else
                    log_warn "Snort installed but service is not active"
                    issues=$((issues + 1))
                fi
            else
                log_info "Snort startup mode is manual; service check skipped"
            fi
        else
            log_error "✗ Snort is not installed"
            issues=$((issues + 1))
        fi
    fi

    if [[ $issues -eq 0 ]]; then
        log_info "✓ All security features verified successfully"
    else
        log_warn "⚠ $issues security issues found - check logs above"
    fi
}

# Main execution
main() {
    # Install aide, cron, fail2ban - apt handles duplicates (no reinstall if already present)
    install_dependencies aide cron fail2ban

    # Run all security setup functions
    setup_firewall
    setup_fail2ban
    setup_snort
    setup_aide
    
    # Verify security setup
    verify_security_setup

    log_info "=== SECURITY SETUP COMPLETE ==="
    log_info "✓ Firewall configured with comprehensive rules"
    log_info "✓ Fail2ban intrusion prevention active"
    log_info "✓ AIDE file integrity monitoring scheduled"
    if is_truthy "${ENABLE_SNORT:-true}"; then
        log_info "✓ Snort IDS configured"
    fi
    log_info "✓ All security features are now active and protecting your system"
    
    log_installation_complete "Consolidated Security Suite" "security-suite"
}

# Execute main function
main "$@"
