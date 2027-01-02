#!/bin/bash
# Regression test: client release downloads are verified against upstream
# SHA-256 digests before extraction, and helper/tool clones are pinned.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LOG_PREFIX="CI"
export LOG_PREFIX
# shellcheck source=lib/test_utils.sh
source "$SCRIPT_DIR/lib/test_utils.sh"

log_header "Client release digest verification and pinned clones"

# shellcheck source=lib/common_functions.sh
source "$PROJECT_ROOT/lib/common_functions.sh"

check_installer_verifies() {
    local rel="$1"
    local repo="$2"
    local file="$PROJECT_ROOT/$rel"
    if ! grep -Fq 'verify_github_release_asset_digest' "$file" || ! grep -Fq "$repo" "$file"; then
        record_test "$rel verifies release digest ($repo)" "FAIL"
        return
    fi
    # Verification must run before any extraction/chmod of the downloaded artifact.
    local verify_line extract_line
    verify_line="$(grep -n 'verify_github_release_asset_digest' "$file" | head -1 | cut -d: -f1)"
    extract_line="$(grep -nE 'extract_archive|chmod \+x .*(ethrex|grandine)' "$file" | head -1 | cut -d: -f1)"
    if [[ -n "$extract_line" && "$verify_line" -lt "$extract_line" ]]; then
        record_test "$rel verifies release digest before extraction ($repo)" "PASS"
    else
        record_test "$rel verifies release digest before extraction ($repo)" "FAIL"
    fi
}

check_installer_verifies "install/execution/besu.sh" "besu-eth/besu"
check_installer_verifies "install/execution/reth.sh" "paradigmxyz/reth"
check_installer_verifies "install/execution/erigon.sh" "erigontech/erigon"
check_installer_verifies "install/execution/nethermind.sh" "NethermindEth/nethermind"
check_installer_verifies "install/execution/nimbus_eth1.sh" "status-im/nimbus-eth1"
check_installer_verifies "install/execution/ethrex.sh" "lambdaclass/ethrex"
check_installer_verifies "install/consensus/lighthouse.sh" "sigp/lighthouse"
check_installer_verifies "install/consensus/lodestar.sh" "ChainSafe/lodestar"
check_installer_verifies "install/consensus/nimbus.sh" "status-im/nimbus-eth2"
check_installer_verifies "install/consensus/teku.sh" "ConsenSys/teku"
check_installer_verifies "install/consensus/grandine.sh" "grandinetech/grandine"

deps="$PROJECT_ROOT/install/utils/install_dependencies.sh"
if grep -Eq 'sh\.rustup\.rs[[:space:]]*\\?\|[[:space:]]*sh' "$deps"; then
    record_test "rustup is not installed via curl | sh" "FAIL"
else
    record_test "rustup is not installed via curl | sh" "PASS"
fi
if grep -Fq 'static.rust-lang.org/rustup/archive/' "$deps" && grep -Fq 'rustup-init.sha256' "$deps"; then
    record_test "rustup-init is pinned and checksum-verified" "PASS"
else
    record_test "rustup-init is pinned and checksum-verified" "FAIL"
fi
if grep -Fq 'ethdo@latest' "$deps"; then
    record_test "ethdo install is pinned to a release tag" "FAIL"
else
    record_test "ethdo install is pinned to a release tag" "PASS"
fi
if grep -Eq "git clone --depth 1 --branch \"?\\\$\{?DEPOSIT_CLI_TAG|git clone --depth 1 --branch \"\\\$repo_tag\"" "$deps" && \
   grep -Fq 'expected_commit=' "$deps"; then
    record_test "ethstaker-deposit-cli clone is pinned to tag and commit" "PASS"
else
    record_test "ethstaker-deposit-cli clone is pinned to tag and commit" "FAIL"
fi

if grep -Fq "git clone --depth 1 --branch \"\$ETHREX_VERSION\"" "$PROJECT_ROOT/install/execution/ethrex.sh"; then
    record_test "ethrex source fallback clone is pinned to the release tag" "PASS"
else
    record_test "ethrex source fallback clone is pinned to the release tag" "FAIL"
fi

if grep -Fq "git clone --depth 1 --branch \"\$release_tag\"" "$PROJECT_ROOT/install/mev/install_ethgas.sh" && \
   ! grep -Eq 'git checkout main|git pull origin main|for candidate in .*latest' "$PROJECT_ROOT/install/mev/install_ethgas.sh"; then
    record_test "ETHGas source clone and Docker image are pinned to the release tag" "PASS"
else
    record_test "ETHGas source clone and Docker image are pinned to the release tag" "FAIL"
fi

if grep -Fq "git clone --depth 1 --branch \"\$ACME_SH_TAG\"" "$PROJECT_ROOT/install/ssl/install_acme_ssl.sh" && \
   grep -Fq 'ACME_SH_COMMIT=' "$PROJECT_ROOT/install/ssl/install_acme_ssl.sh"; then
    record_test "acme.sh clone is pinned to tag and commit" "PASS"
else
    record_test "acme.sh clone is pinned to tag and commit" "FAIL"
fi

# Helper behavior: release asset digest verification accepts a matching digest
# and rejects a mismatched or missing one.
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
printf 'release-fixture\n' > "$tmp_dir/asset.tar.gz"
good_sha="$(sha256sum "$tmp_dir/asset.tar.gz" | awk '{print $1}')"
release_json_good="$(printf '{"assets":[{"name":"asset.tar.gz","digest":"sha256:%s"}]}' "$good_sha")"
release_json_bad='{"assets":[{"name":"asset.tar.gz","digest":"sha256:0000000000000000000000000000000000000000000000000000000000000000"}]}'
release_json_missing='{"assets":[]}'

github_latest_release_json() { printf '%s\n' "$release_json_good"; }
if verify_github_release_asset_digest "$tmp_dir/asset.tar.gz" "owner/repo" "asset.tar.gz" >/dev/null 2>&1; then
    record_test "verify_github_release_asset_digest accepts a matching digest" "PASS"
else
    record_test "verify_github_release_asset_digest accepts a matching digest" "FAIL"
fi
github_latest_release_json() { printf '%s\n' "$release_json_bad"; }
if verify_github_release_asset_digest "$tmp_dir/asset.tar.gz" "owner/repo" "asset.tar.gz" >/dev/null 2>&1; then
    record_test "verify_github_release_asset_digest rejects a mismatched digest" "FAIL"
else
    record_test "verify_github_release_asset_digest rejects a mismatched digest" "PASS"
fi
github_latest_release_json() { printf '%s\n' "$release_json_missing"; }
if verify_github_release_asset_digest "$tmp_dir/asset.tar.gz" "owner/repo" "asset.tar.gz" >/dev/null 2>&1; then
    record_test "verify_github_release_asset_digest rejects a missing digest" "FAIL"
else
    record_test "verify_github_release_asset_digest rejects a missing digest" "PASS"
fi

print_test_summary
