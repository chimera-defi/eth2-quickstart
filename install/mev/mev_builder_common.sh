#!/bin/bash

# Shared helper for MEV installers: enable the MEV builder in deployed
# consensus client configs once a relay is running, then restart CL/validator.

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

# Patch deployed consensus client configs: the base configs disable the MEV builder
# by default. Uncomment/update the relevant lines and restart any running consensus
# service so it picks up the builder endpoint.
patch_consensus_mev_builder() {
    local patched=0

    local prysm_beacon="$HOME/prysm/prysm_beacon_conf.yaml"
    local prysm_validator="$HOME/prysm/prysm_validator_conf.yaml"
    if [[ -f "$prysm_beacon" ]] && grep -q '^# http-mev-relay:' "$prysm_beacon"; then
        sed -i 's/^# \(http-mev-relay:.*\)$/\1/' "$prysm_beacon"
        log_info "Prysm beacon: enabled http-mev-relay in $prysm_beacon"
        patched=1
    fi
    if [[ -f "$prysm_validator" ]] && grep -q '^# enable-builder:' "$prysm_validator"; then
        sed -i 's/^# \(enable-builder:.*\)$/\1/' "$prysm_validator"
        log_info "Prysm validator: enabled enable-builder in $prysm_validator"
        patched=1
    fi

    local grandine_config="$HOME/grandine/grandine.toml"
    if [[ -f "$grandine_config" ]] && grep -q '^# builder_' "$grandine_config"; then
        sed -i 's/^# \(builder_boost_factor .*\)$/\1/; s/^# \(builder_endpoint .*\)$/\1/' "$grandine_config"
        log_info "Grandine: enabled builder settings in $grandine_config"
        patched=1
    fi

    local teku_beacon_config="$HOME/teku/beacon.yaml"
    local teku_validator_config="$HOME/teku/validator.yaml"
    # Older installs carried builder-registration-default-enabled in the beacon
    # config. Teku rejects that key; the valid validator-client option is
    # validators-builder-registration-default-enabled. Remove the misplaced key
    # when present and enable the valid one in validator.yaml.
    if [[ -f "$teku_beacon_config" ]] && grep -q '^builder-registration-default-enabled:' "$teku_beacon_config"; then
        sed -i '/^builder-registration-default-enabled:/d' "$teku_beacon_config"
        log_info "Teku: removed misplaced builder-registration-default-enabled from $teku_beacon_config"
        patched=1
    fi
    if [[ -f "$teku_validator_config" ]]; then
        if grep -q '^validators-builder-registration-default-enabled: false' "$teku_validator_config"; then
            sed -i 's/^validators-builder-registration-default-enabled: false/validators-builder-registration-default-enabled: true/' "$teku_validator_config"
            log_info "Teku: enabled validators-builder-registration-default-enabled in $teku_validator_config"
            patched=1
        elif ! grep -q '^validators-builder-registration-default-enabled: true' "$teku_validator_config"; then
            printf '\nvalidators-builder-registration-default-enabled: true\n' >> "$teku_validator_config"
            log_info "Teku: enabled validators-builder-registration-default-enabled in $teku_validator_config"
            patched=1
        fi
    fi

    local nimbus_config="$HOME/nimbus/nimbus.toml"
    if [[ -f "$nimbus_config" ]] && grep -q '^payload-builder = false' "$nimbus_config"; then
        sed -i 's/^payload-builder = false$/payload-builder = true/' "$nimbus_config"
        log_info "Nimbus: enabled payload-builder in $nimbus_config"
        patched=1
    fi

    local lodestar_config="$HOME/lodestar/beacon.config.json"
    if [[ -f "$lodestar_config" ]]; then
        if python3 -c "
import json, sys
with open(sys.argv[1]) as f: c = json.load(f)
if isinstance(c.get('builder'), dict) and c['builder'].get('enabled') is False:
    c['builder']['enabled'] = True
    with open(sys.argv[1], 'w') as f: json.dump(c, f, indent=2)
    sys.exit(0)
sys.exit(1)
" "$lodestar_config" 2>/dev/null; then
            log_info "Lodestar: enabled builder in $lodestar_config"
            patched=1
        fi
    fi

    if [[ "$patched" -eq 0 ]]; then
        log_warn "No consensus client config found — install a consensus client first, then enable the MEV builder flag in its config manually."
    fi

    if [[ "$patched" -eq 1 ]]; then
        log_info "MEV builder enabled in consensus config(s) — restarting affected services..."
        if systemctl is-active --quiet cl 2>/dev/null; then
            sudo systemctl restart cl
        fi
        if systemctl is-active --quiet validator 2>/dev/null; then
            sudo systemctl restart validator
        fi
    fi
}
