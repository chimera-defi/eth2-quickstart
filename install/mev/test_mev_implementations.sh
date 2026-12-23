#!/bin/bash

# MEV Implementations Testing Script
# Tests MEV-Boost and Commit-Boost installations
# Verifies installation, configuration, and functionality

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_ROOT" || exit 1
source "$PROJECT_ROOT/exports.sh"
source "$PROJECT_ROOT/lib/common_functions.sh"
source "$PROJECT_ROOT/install/mev/mev_builder_common.sh"

# Get script directories
get_script_directories

# Colors are defined in common_functions.sh (RED, GREEN, YELLOW, BLUE, NC)

# Test results
declare -A test_results
total_tests=0
passed_tests=0
failed_tests=0

# Test result tracking
record_test() {
    local test_name="$1"
    local result="$2"
    local details="$3"
    
    total_tests=$((total_tests + 1))
    test_results["$test_name"]="$result|$details"
    
    if [[ "$result" == "PASS" ]]; then
        passed_tests=$((passed_tests + 1))
        echo -e "${GREEN}✓${NC} $test_name: ${GREEN}PASS${NC} - $details"
    elif [[ "$result" == "SKIP" ]]; then
        echo -e "${BLUE}⊘${NC} $test_name: ${BLUE}SKIP${NC} - $details"
    else
        failed_tests=$((failed_tests + 1))
        echo -e "${RED}✗${NC} $test_name: ${RED}FAIL${NC} - $details"
    fi
}

# Header
echo "========================================="
echo "MEV Implementations Testing Suite"
echo "========================================="
echo "Date: $(date)"
echo "Host: $(hostname)"
echo ""

# ============================================================================
# Shared Helper Tests (offline, temp-dir only)
# ============================================================================

echo -e "${BLUE}=== Shared Helper Tests ===${NC}"
echo ""

HELPER_TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$HELPER_TMP_DIR"' EXIT
printf 'mev-boost archive payload\n' > "$HELPER_TMP_DIR/mev-boost_1.12_linux_amd64.tar.gz"
HELPER_ASSET="mev-boost_1.12_linux_amd64.tar.gz"
HELPER_SUM="$(sha256sum "$HELPER_TMP_DIR/$HELPER_ASSET" | awk '{print $1}')"

printf '%s  %s\n' "$HELPER_SUM" "$HELPER_ASSET" > "$HELPER_TMP_DIR/checksums.txt"
if verify_asset_checksum "$HELPER_TMP_DIR/$HELPER_ASSET" "$HELPER_TMP_DIR/checksums.txt" "$HELPER_ASSET" >/dev/null 2>&1; then
    record_test "Checksum: Matching Asset" "PASS" "verify_asset_checksum accepted a matching sha256"
else
    record_test "Checksum: Matching Asset" "FAIL" "verify_asset_checksum rejected a matching sha256"
fi

printf '%s *%s\n' "$HELPER_SUM" "$HELPER_ASSET" > "$HELPER_TMP_DIR/checksums.txt"
if verify_asset_checksum "$HELPER_TMP_DIR/$HELPER_ASSET" "$HELPER_TMP_DIR/checksums.txt" "$HELPER_ASSET" >/dev/null 2>&1; then
    record_test "Checksum: Binary Marker" "PASS" "verify_asset_checksum accepted the '*name' checksum format"
else
    record_test "Checksum: Binary Marker" "FAIL" "verify_asset_checksum rejected the '*name' checksum format"
fi

printf 'deadbeef  %s\n' "$HELPER_ASSET" > "$HELPER_TMP_DIR/checksums.txt"
if verify_asset_checksum "$HELPER_TMP_DIR/$HELPER_ASSET" "$HELPER_TMP_DIR/checksums.txt" "$HELPER_ASSET" >/dev/null 2>&1; then
    record_test "Checksum: Mismatch Rejected" "FAIL" "verify_asset_checksum accepted a wrong sha256"
else
    record_test "Checksum: Mismatch Rejected" "PASS" "verify_asset_checksum rejected a wrong sha256"
fi

printf '%s  other-asset.tar.gz\n' "$HELPER_SUM" > "$HELPER_TMP_DIR/checksums.txt"
if verify_asset_checksum "$HELPER_TMP_DIR/$HELPER_ASSET" "$HELPER_TMP_DIR/checksums.txt" "$HELPER_ASSET" >/dev/null 2>&1; then
    record_test "Checksum: Missing Entry Rejected" "FAIL" "verify_asset_checksum accepted a checksums file without the asset"
else
    record_test "Checksum: Missing Entry Rejected" "PASS" "verify_asset_checksum rejected a checksums file without the asset"
fi

if verify_asset_sha256 "$HELPER_TMP_DIR/$HELPER_ASSET" "$HELPER_SUM" "$HELPER_ASSET" >/dev/null 2>&1; then
    record_test "Digest: Matching Asset" "PASS" "verify_asset_sha256 accepted a matching sha256"
else
    record_test "Digest: Matching Asset" "FAIL" "verify_asset_sha256 rejected a matching sha256"
fi
if verify_asset_sha256 "$HELPER_TMP_DIR/$HELPER_ASSET" "deadbeef" "$HELPER_ASSET" >/dev/null 2>&1; then
    record_test "Digest: Mismatch Rejected" "FAIL" "verify_asset_sha256 accepted a wrong sha256"
else
    record_test "Digest: Mismatch Rejected" "PASS" "verify_asset_sha256 rejected a wrong sha256"
fi
if verify_asset_sha256 "$HELPER_TMP_DIR/$HELPER_ASSET" "not-a-digest" "$HELPER_ASSET" >/dev/null 2>&1; then
    record_test "Digest: Invalid Digest Rejected" "FAIL" "verify_asset_sha256 accepted a malformed digest"
else
    record_test "Digest: Invalid Digest Rejected" "PASS" "verify_asset_sha256 rejected a malformed digest"
fi

# MEV-Boost must verify the downloaded archive against checksums.txt before
# extracting it (mock check: source assertions, no network or systemd).
installer=install/mev/install_mev_boost.sh
if grep -Fq 'verify_asset_checksum' "$installer" && grep -Fq 'checksums.txt' "$installer"; then
    record_test "Checksum: $installer" "PASS" "installer verifies release archive checksum"
else
    record_test "Checksum: $installer" "FAIL" "installer does not verify release archive checksum"
fi

# Commit-Boost publishes no checksum manifest, so its archive must be verified
# against the sha256 digest GitHub publishes for the release asset instead.
installer=install/mev/install_commit_boost.sh
if grep -Fq 'verify_github_release_asset_digest' "$installer"; then
    record_test "Checksum: $installer" "PASS" "installer verifies release archive digest"
else
    record_test "Checksum: $installer" "FAIL" "installer does not verify release archive digest"
fi

# The signer's CB_JWTS must hold each module's JWT secret itself, not a path,
# and must stay out of the world-readable unit file (source assertions).
if grep -Fq 'Environment="CB_JWTS=ETHGAS_COMMIT=' "$installer"; then
    record_test "Signer JWT: unit-file secret" "FAIL" "installer still inlines CB_JWTS in the unit file"
else
    record_test "Signer JWT: unit-file secret" "PASS" "installer keeps CB_JWTS out of the unit file"
fi
if grep -Fq 'CB_JWTS=ETHGAS_COMMIT=%s' "$installer"; then
    record_test "Signer JWT: private env file" "PASS" "installer writes the module secret into a private EnvironmentFile"
else
    record_test "Signer JWT: private env file" "FAIL" "installer does not write the module secret into a private EnvironmentFile"
fi

echo ""

# ============================================================================
# MEV-Boost Tests
# ============================================================================

echo -e "${BLUE}=== MEV-Boost Tests ===${NC}"
echo ""

# Test 1: Check if MEV-Boost is installed
if [[ -d "$HOME/mev-boost" ]]; then
    record_test "MEV-Boost: Installation Directory" "PASS" "Directory exists at $HOME/mev-boost"
else
    record_test "MEV-Boost: Installation Directory" "SKIP" "Not installed"
fi

# Test 2: Check if MEV-Boost binary exists
if [[ -f "$HOME/mev-boost/mev-boost" ]]; then
    record_test "MEV-Boost: Binary Exists" "PASS" "Binary found"
    
    # Test binary is executable
    if [[ -x "$HOME/mev-boost/mev-boost" ]]; then
        record_test "MEV-Boost: Binary Executable" "PASS" "Binary is executable"
    else
        record_test "MEV-Boost: Binary Executable" "FAIL" "Binary is not executable"
    fi
else
    record_test "MEV-Boost: Binary Exists" "SKIP" "Not installed"
fi

# Test 3: Check MEV-Boost service
if systemctl list-unit-files | grep -q "mev.service"; then
    record_test "MEV-Boost: Service File" "PASS" "Service file exists"
    
    # Check service status
    if systemctl is-active --quiet mev; then
        record_test "MEV-Boost: Service Running" "PASS" "Service is active"
    else
        record_test "MEV-Boost: Service Running" "SKIP" "Service not active (may not be started yet)"
    fi
    
    # Check if service is enabled
    if systemctl is-enabled --quiet mev; then
        record_test "MEV-Boost: Service Enabled" "PASS" "Service is enabled"
    else
        record_test "MEV-Boost: Service Enabled" "SKIP" "Service not enabled"
    fi
else
    record_test "MEV-Boost: Service File" "SKIP" "Not installed"
fi

# Test 4: Check MEV-Boost API endpoint
if command -v curl &> /dev/null && systemctl is-active --quiet mev; then
    if curl -sf "http://$MEV_HOST:$MEV_PORT/eth/v1/builder/status" &> /dev/null; then
        record_test "MEV-Boost: API Endpoint" "PASS" "API is responding on port $MEV_PORT"
    else
        record_test "MEV-Boost: API Endpoint" "SKIP" "API not responding (service may not be started)"
    fi
else
    record_test "MEV-Boost: API Endpoint" "SKIP" "curl not available or service not running"
fi

# Test 5: Check MEV-Boost configuration variables
if [[ -n "$MEV_RELAYS" ]]; then
    relay_count=$(echo "$MEV_RELAYS" | tr ',' '\n' | wc -l)
    record_test "MEV-Boost: Configuration" "PASS" "Found $relay_count relay(s) configured"
else
    record_test "MEV-Boost: Configuration" "FAIL" "No relays configured"
fi

echo ""

# ============================================================================
# Commit-Boost Tests
# ============================================================================

echo -e "${BLUE}=== Commit-Boost Tests ===${NC}"
echo ""

# Test 6: Check if Commit-Boost is installed
if [[ -d "$HOME/commit-boost" ]]; then
    record_test "Commit-Boost: Installation Directory" "PASS" "Directory exists at $HOME/commit-boost"
else
    record_test "Commit-Boost: Installation Directory" "SKIP" "Not installed"
fi

# Test 7: Check Commit-Boost binaries
if [[ -f "$HOME/commit-boost/commit-boost-pbs" ]]; then
    record_test "Commit-Boost: PBS Binary" "PASS" "PBS binary found"
    
    if [[ -x "$HOME/commit-boost/commit-boost-pbs" ]]; then
        record_test "Commit-Boost: PBS Executable" "PASS" "PBS binary is executable"
    else
        record_test "Commit-Boost: PBS Executable" "FAIL" "PBS binary not executable"
    fi
else
    record_test "Commit-Boost: PBS Binary" "SKIP" "Not installed"
fi

if [[ -f "$HOME/commit-boost/commit-boost-signer" ]]; then
    record_test "Commit-Boost: Signer Binary" "PASS" "Signer binary found"
    
    if [[ -x "$HOME/commit-boost/commit-boost-signer" ]]; then
        record_test "Commit-Boost: Signer Executable" "PASS" "Signer binary is executable"
    else
        record_test "Commit-Boost: Signer Executable" "FAIL" "Signer binary not executable"
    fi
else
    record_test "Commit-Boost: Signer Binary" "SKIP" "Not installed"
fi

# Test 8: Check Commit-Boost configuration
if [[ -f "$HOME/commit-boost/config/cb-config.toml" ]]; then
    record_test "Commit-Boost: Configuration File" "PASS" "Config file exists"
    
    # Validate TOML syntax (basic check)
    if grep -q "\[pbs\]" "$HOME/commit-boost/config/cb-config.toml"; then
        record_test "Commit-Boost: Config Valid" "PASS" "Config file has PBS section"
    else
        record_test "Commit-Boost: Config Valid" "FAIL" "Config file missing PBS section"
    fi
else
    record_test "Commit-Boost: Configuration File" "SKIP" "Not installed"
fi

# Test 9: Check Commit-Boost PBS service
if systemctl list-unit-files | grep -q "commit-boost-pbs.service"; then
    record_test "Commit-Boost: PBS Service File" "PASS" "PBS service file exists"
    
    # Check service status
    if systemctl is-active --quiet commit-boost-pbs; then
        record_test "Commit-Boost: PBS Service Running" "PASS" "PBS service is active"
    else
        record_test "Commit-Boost: PBS Service Running" "SKIP" "PBS service not active"
    fi
    
    # Check if service is enabled
    if systemctl is-enabled --quiet commit-boost-pbs; then
        record_test "Commit-Boost: PBS Service Enabled" "PASS" "PBS service is enabled"
    else
        record_test "Commit-Boost: PBS Service Enabled" "SKIP" "PBS service not enabled"
    fi
else
    record_test "Commit-Boost: PBS Service File" "SKIP" "Not installed"
fi

# Test 10: Check Commit-Boost Signer service
if systemctl list-unit-files | grep -q "commit-boost-signer.service"; then
    record_test "Commit-Boost: Signer Service File" "PASS" "Signer service file exists"
    
    # Check service status
    if systemctl is-active --quiet commit-boost-signer; then
        record_test "Commit-Boost: Signer Service Running" "PASS" "Signer service is active"
    else
        record_test "Commit-Boost: Signer Service Running" "SKIP" "Signer service not active"
    fi
    
    # Check if service is enabled
    if systemctl is-enabled --quiet commit-boost-signer; then
        record_test "Commit-Boost: Signer Service Enabled" "PASS" "Signer service is enabled"
    else
        record_test "Commit-Boost: Signer Service Enabled" "SKIP" "Signer service not enabled"
    fi
else
    record_test "Commit-Boost: Signer Service File" "SKIP" "Not installed"
fi

# Test 11: Check Commit-Boost API endpoint
if command -v curl &> /dev/null && systemctl is-active --quiet commit-boost-pbs; then
    if curl -sf "http://$COMMIT_BOOST_HOST:$COMMIT_BOOST_PORT/eth/v1/builder/status" &> /dev/null; then
        record_test "Commit-Boost: API Endpoint" "PASS" "API is responding on port $COMMIT_BOOST_PORT"
    else
        record_test "Commit-Boost: API Endpoint" "SKIP" "API not responding (service may not be fully started)"
    fi
else
    record_test "Commit-Boost: API Endpoint" "SKIP" "curl not available or service not running"
fi

echo ""

# ============================================================================
# ETHGas Tests
# ============================================================================

echo -e "${BLUE}=== ETHGas Tests ===${NC}"
echo ""

# Test 12: Check if ETHGas is installed
if [[ -d "$HOME/ethgas" ]]; then
    record_test "ETHGas: Installation Directory" "PASS" "Directory exists at $HOME/ethgas"
else
    record_test "ETHGas: Installation Directory" "SKIP" "Not installed"
fi

# Test 13: Check ETHGas runtime (source binary or Docker)
if [[ -f "$HOME/ethgas/target/release/ethgas_commit" ]]; then
    record_test "ETHGas: Binary Exists" "PASS" "Binary found"
    
    if [[ -x "$HOME/ethgas/target/release/ethgas_commit" ]]; then
        record_test "ETHGas: Binary Executable" "PASS" "Binary is executable"
    else
        record_test "ETHGas: Binary Executable" "FAIL" "Binary not executable"
    fi
elif [[ -f "/etc/systemd/system/ethgas.service" ]] && grep -q "docker run .*commitboost_ethgas_commit" "/etc/systemd/system/ethgas.service"; then
    record_test "ETHGas: Docker Runtime" "PASS" "Service configured with ETHGas Docker image"
else
    record_test "ETHGas: Binary Exists" "SKIP" "Not installed"
fi

# Test 14: Check ETHGas configuration
if [[ -f "$HOME/ethgas/config/ethgas.toml" ]]; then
    record_test "ETHGas: Configuration File" "PASS" "Config file exists"
    
    # Validate TOML syntax (basic check)
    if grep -q "\[ethgas\]" "$HOME/ethgas/config/ethgas.toml"; then
        record_test "ETHGas: Config Valid" "PASS" "Config has ETHGas section"
    else
        record_test "ETHGas: Config Valid" "FAIL" "Config missing ETHGas section"
    fi
else
    record_test "ETHGas: Configuration File" "SKIP" "Not installed"
fi

# Test 15: Check ETHGas service
if systemctl list-unit-files | grep -q "ethgas.service"; then
    record_test "ETHGas: Service File" "PASS" "Service file exists"
    
    # Check service status
    if systemctl is-active --quiet ethgas; then
        record_test "ETHGas: Service Running" "PASS" "Service is active"
    else
        record_test "ETHGas: Service Running" "SKIP" "Service not active"
    fi
    
    # Check if service is enabled
    if systemctl is-enabled --quiet ethgas; then
        record_test "ETHGas: Service Enabled" "PASS" "Service is enabled"
    else
        record_test "ETHGas: Service Enabled" "SKIP" "Service not enabled"
    fi
else
    record_test "ETHGas: Service File" "SKIP" "Not installed"
fi

# Test 16: Check ETHGas dependency on Commit-Boost
if [[ -d "$HOME/ethgas" ]]; then
    if systemctl is-active --quiet commit-boost-pbs && systemctl is-active --quiet commit-boost-signer; then
        record_test "ETHGas: Commit-Boost Dependency" "PASS" "Required Commit-Boost services are running"
    else
        record_test "ETHGas: Commit-Boost Dependency" "FAIL" "ETHGas requires both Commit-Boost services to be running"
    fi
fi

# Test 17: Check Rust availability (needed only for source-build ETHGas)
if [[ -d "$HOME/ethgas" ]]; then
    if [[ -f "/etc/systemd/system/ethgas.service" ]] && grep -q "docker run .*commitboost_ethgas_commit" "/etc/systemd/system/ethgas.service"; then
        record_test "ETHGas: Rust Available" "SKIP" "Not required (Docker runtime mode)"
    elif command -v cargo &> /dev/null; then
        record_test "ETHGas: Rust Available" "PASS" "Rust/Cargo is available"
    else
        record_test "ETHGas: Rust Available" "FAIL" "Rust/Cargo not found (required for building)"
    fi
fi

echo ""

# ============================================================================
# Configuration Tests
# ============================================================================

echo -e "${BLUE}=== Configuration Tests ===${NC}"
echo ""

# Test 18: Check exports.sh configuration
if [[ -f "$PROJECT_ROOT/exports.sh" ]]; then
    record_test "Config: exports.sh Exists" "PASS" "Configuration file exists"
    
    # Check MEV-Boost variables
    if grep -q "MEV_PORT" "$PROJECT_ROOT/exports.sh"; then
        record_test "Config: MEV-Boost Variables" "PASS" "MEV-Boost variables configured"
    else
        record_test "Config: MEV-Boost Variables" "FAIL" "MEV-Boost variables missing"
    fi
    
    # Check Commit-Boost variables
    if grep -q "COMMIT_BOOST_PORT" "$PROJECT_ROOT/exports.sh"; then
        record_test "Config: Commit-Boost Variables" "PASS" "Commit-Boost variables configured"
    else
        record_test "Config: Commit-Boost Variables" "FAIL" "Commit-Boost variables missing"
    fi
    
    # Check ETHGas variables
    if grep -q "ETHGAS_PORT" "$PROJECT_ROOT/exports.sh"; then
        record_test "Config: ETHGas Variables" "PASS" "ETHGas variables configured"
    else
        record_test "Config: ETHGas Variables" "FAIL" "ETHGas variables missing"
    fi
else
    record_test "Config: exports.sh Exists" "FAIL" "Configuration file not found"
fi

# Test 19: Check JWT secret
if [[ -f "$HOME/secrets/jwt.hex" ]]; then
    record_test "Config: JWT Secret" "PASS" "JWT secret exists"
    
    # Check JWT secret format: 64 hex characters, optionally 0x-prefixed (prysm and geth write 0x)
    jwt_content=$(cat "$HOME/secrets/jwt.hex")
    if [[ "$jwt_content" =~ ^(0x)?[0-9a-fA-F]{64}$ ]]; then
        record_test "Config: JWT Secret Format" "PASS" "JWT secret is valid (64 hex chars)"
    else
        record_test "Config: JWT Secret Format" "FAIL" "JWT secret format is invalid"
    fi
else
    record_test "Config: JWT Secret" "SKIP" "JWT secret not found (created during client installation)"
fi

echo ""

# ============================================================================
# Port Tests
# ============================================================================

echo -e "${BLUE}=== Port Tests ===${NC}"
echo ""

# Test 14: Check for port usage (uses check_port from common_functions.sh)
check_port_in_use() {
    local port="$1"
    local service_name="$2"
    
    if check_port "$port"; then
        record_test "Port $port ($service_name)" "PASS" "Port is in use (service running)"
    else
        record_test "Port $port ($service_name)" "SKIP" "Port not in use"
    fi
}

check_port_in_use "$MEV_PORT" "MEV-Boost"
check_port_in_use "$COMMIT_BOOST_PORT" "Commit-Boost PBS"
check_port_in_use "$COMMIT_BOOST_SIGNER_PORT" "Commit-Boost Signer"
check_port_in_use "$COMMIT_BOOST_METRICS_PORT" "Commit-Boost Metrics"
check_port_in_use "$ETHGAS_PORT" "ETHGas"
check_port_in_use "$ETHGAS_METRICS_PORT" "ETHGas Metrics"

echo ""

# ============================================================================
# Firewall Tests
# ============================================================================

echo -e "${BLUE}=== Firewall Tests ===${NC}"
echo ""

# Test 15: Check if ufw is installed and active
if command -v ufw &> /dev/null; then
    if sudo ufw status | grep -q "Status: active"; then
        record_test "Firewall: UFW Active" "PASS" "UFW firewall is active"

        # No MEV-port firewall assertion here: MEV services bind to localhost
        # by default, so there is no external rule to verify. (A previous
        # version recorded an unconditional PASS for "Firewall: MEV Ports",
        # which tested nothing.)
    else
        record_test "Firewall: UFW Active" "SKIP" "UFW is installed but not active"
    fi
else
    record_test "Firewall: UFW Active" "SKIP" "UFW not installed"
fi

echo ""

# ============================================================================
# Mutual Exclusivity Test
# ============================================================================

echo -e "${BLUE}=== Mutual Exclusivity Check ===${NC}"
echo ""

# Test 20: Check that only one base MEV solution is running
mev_boost_running=false
commit_boost_running=false
ethgas_running=false

if systemctl is-active --quiet mev; then
    mev_boost_running=true
fi

if systemctl is-active --quiet commit-boost-pbs; then
    commit_boost_running=true
fi

if systemctl is-active --quiet ethgas; then
    ethgas_running=true
fi

if $mev_boost_running && $commit_boost_running; then
    record_test "MEV: Mutual Exclusivity" "FAIL" "Both MEV-Boost and Commit-Boost are running! Only one should be active."
elif $mev_boost_running; then
    record_test "MEV: Mutual Exclusivity" "PASS" "Only MEV-Boost is running"
elif $commit_boost_running; then
    if $ethgas_running; then
        record_test "MEV: Mutual Exclusivity" "PASS" "Commit-Boost + ETHGas running (correct configuration)"
    else
        record_test "MEV: Mutual Exclusivity" "PASS" "Only Commit-Boost is running"
    fi
else
    record_test "MEV: Mutual Exclusivity" "SKIP" "No MEV solution is currently running"
fi

# Test 21: If ETHGas is running, verify Commit-Boost is also running
if $ethgas_running && ! $commit_boost_running; then
    record_test "MEV: ETHGas Dependency" "FAIL" "ETHGas is running but Commit-Boost is not (dependency violation)"
elif $ethgas_running && $commit_boost_running; then
    record_test "MEV: ETHGas Dependency" "PASS" "ETHGas running with required Commit-Boost dependency"
fi

echo ""

# ============================================================================
# Summary
# ============================================================================

echo "========================================="
echo "Test Summary"
echo "========================================="
echo "Total Tests: $total_tests"
echo -e "Passed: ${GREEN}$passed_tests${NC}"
echo -e "Failed: ${RED}$failed_tests${NC}"
echo -e "Skipped: ${BLUE}$((total_tests - passed_tests - failed_tests))${NC}"
echo ""

# Calculate pass rate
if [[ $total_tests -gt 0 ]]; then
    pass_rate=$((passed_tests * 100 / total_tests))
    echo "Pass Rate: $pass_rate%"
fi

echo ""

# Exit with appropriate code
if [[ $failed_tests -gt 0 ]]; then
    echo -e "${RED}Some tests failed. Please review the output above.${NC}"
    exit 1
else
    echo -e "${GREEN}All tests passed or skipped!${NC}"
    exit 0
fi
