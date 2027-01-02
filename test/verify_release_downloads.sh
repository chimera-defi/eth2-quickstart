#!/bin/bash
# Live proof helper: download the current upstream client release assets and
# verify each one with the same helpers the installers use. No client is
# extracted or started. Run manually (downloads ~1.8 GB, then deletes each asset).
#
# Usage: bash test/verify_release_downloads.sh

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=lib/common_functions.sh
source "$PROJECT_ROOT/lib/common_functions.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/verify-releases.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

latest_tag() {
    curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" | sed 's#.*/tag/##'
}

asset_url_from_release_page() {
    local repo="$1" tag="$2" pattern="$3"
    curl -fsSL "https://github.com/${repo}/releases/expanded_assets/${tag}" \
        | grep -oE 'href="/[^"]*releases/download/[^"]+"' \
        | sed 's/^href="//; s/"$//' \
        | grep -E "/${pattern}$" | head -1 \
        | sed 's#^#https://github.com#'
}

fetch() {
    local url="$1" out="$2"
    curl -fsSL --retry 3 -o "$out" "$url"
}

VERIFIED=0

check_with_checksums() {
    local label="$1" repo="$2" asset_name="$3" checksums_name="$4"
    local tag base file url
    tag="$(latest_tag "$repo")"
    base="https://github.com/${repo}/releases/download/${tag}"
    file="$WORK/$asset_name"
    printf '== %s (%s)\n' "$label" "$tag"
    fetch "${base}/${asset_name}" "$file"
    fetch "${base}/${checksums_name}" "$WORK/${checksums_name}"
    verify_asset_checksum "$file" "$WORK/${checksums_name}" "$asset_name"
    rm -f "$file" "$WORK/${checksums_name}"
    VERIFIED=$((VERIFIED + 1))
}

check_with_github_digest() {
    local label="$1" repo="$2" asset_name="$3"
    local tag base file url
    tag="$(latest_tag "$repo")"
    base="https://github.com/${repo}/releases/download/${tag}"
    file="$WORK/$asset_name"
    printf '== %s (%s)\n' "$label" "$tag"
    fetch "${base}/${asset_name}" "$file"
    verify_github_release_asset_digest "$file" "$repo" "$asset_name"
    rm -f "$file"
    VERIFIED=$((VERIFIED + 1))
}

# Upstreams that publish a checksum manifest on the release page.
check_with_checksums "besu" "besu-eth/besu" "besu-26.12.1.tar.gz" "besu-26.12.1.tar.gz.sha256"
check_with_checksums "erigon" "erigontech/erigon" "erigon_v3.9.0_linux_amd64.tar.gz" "erigon_v3.9.0_checksums.txt"
check_with_checksums "nethermind" "NethermindEth/nethermind" \
    "$(basename "$(asset_url_from_release_page "NethermindEth/nethermind" "$(latest_tag "NethermindEth/nethermind")" 'nethermind-.*-linux-x64\.zip')")" \
    "SHA256SUMS"
check_with_checksums "ethrex" "lambdaclass/ethrex" "ethrex-linux-x86_64" "SHA256SUMS"
check_with_checksums "teku" "ConsenSys/teku" "teku-26.12.1.tar.gz" "teku-26.12.1.tar.gz.sha256"

# Upstreams without a checksum manifest: verify against GitHub release asset digest.
check_with_github_digest "reth" "paradigmxyz/reth" "reth-v2.12.1-x86_64-unknown-linux-gnu.tar.gz"
check_with_github_digest "lighthouse" "sigp/lighthouse" "lighthouse-v9.0.0-x86_64-unknown-linux-gnu.tar.gz"
check_with_github_digest "lodestar" "ChainSafe/lodestar" "lodestar-v2.1.1-linux-amd64.tar.gz"
check_with_github_digest "nimbus" "status-im/nimbus-eth2" \
    "$(basename "$(asset_url_from_release_page "status-im/nimbus-eth2" "$(latest_tag "status-im/nimbus-eth2")" 'nimbus-eth2_Linux_amd64_.*\.tar\.gz')")"
check_with_github_digest "nimbus_eth1" "status-im/nimbus-eth1" \
    "$(basename "$(asset_url_from_release_page "status-im/nimbus-eth1" "$(latest_tag "status-im/nimbus-eth1")" 'nimbus-linux-amd64-.*\.tar\.gz')")"
check_with_github_digest "grandine" "grandinetech/grandine" "grandine-3.0.0-linux-x64"

printf '\nVerified %d client release assets.\n' "$VERIFIED"
