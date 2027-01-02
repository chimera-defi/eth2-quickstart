#!/bin/bash
# Regression test: Prysm wrapper is pinned to a tagged release with a checked
# digest and upstream binary verification is never disabled.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
export LOG_PREFIX="CI"
# shellcheck source=lib/test_utils.sh
source "$SCRIPT_DIR/lib/test_utils.sh"

PRYSM_SH="$PROJECT_ROOT/install/consensus/prysm.sh"
EXPORTS_SH="$PROJECT_ROOT/exports.sh"

log_header "Prysm wrapper pinning and verification"

if grep -Eq '^[[:space:]]*(export[[:space:]]+)?PRYSM_ALLOW_UNVERIFIED_BINARIES=' "$EXPORTS_SH"; then
    record_test "Prysm binary verification is not disabled in exports.sh" "FAIL"
else
    record_test "Prysm binary verification is not disabled in exports.sh" "PASS"
fi

if grep -Eq 'raw\.githubusercontent\.com/prysmaticlabs/prysm/(master|main)/prysm\.sh' "$PRYSM_SH"; then
    record_test "Prysm wrapper is not fetched from unpinned branch head" "FAIL"
else
    record_test "Prysm wrapper is not fetched from unpinned branch head" "PASS"
fi

P_TAG="$(sed -n 's/^PRYSM_SCRIPT_TAG="\([^"]*\)".*/\1/p' "$PRYSM_SH" | head -1)"
P_SHA="$(sed -n 's/^PRYSM_SCRIPT_SHA256="\([^"]*\)".*/\1/p' "$PRYSM_SH" | head -1)"
if [[ "$P_TAG" =~ ^v[0-9]+\.[0-9]+ ]]; then
    record_test "Prysm wrapper is pinned to a release tag ($P_TAG)" "PASS"
else
    record_test "Prysm wrapper is pinned to a release tag" "FAIL"
fi

if [[ "$P_SHA" =~ ^[0-9a-f]{64}$ ]]; then
    record_test "Prysm wrapper has a pinned sha256 digest" "PASS"
else
    record_test "Prysm wrapper has a pinned sha256 digest" "FAIL"
fi

if grep -Fq "verify_asset_sha256 \"prysm.sh.download\" \"\$PRYSM_SCRIPT_SHA256\"" "$PRYSM_SH"; then
    record_test "Prysm wrapper digest is enforced before chmod/execution" "PASS"
else
    record_test "Prysm wrapper digest is enforced before chmod/execution" "FAIL"
fi

if grep -Fq 'PRYSM_SIGNING_KEY=' "$PRYSM_SH" && grep -Fq 'gpg --import' "$PRYSM_SH" && grep -Fq 'gnupg' "$PRYSM_SH"; then
    record_test "Prysm installer ensures gpg and Prysm signing key are present" "PASS"
else
    record_test "Prysm installer ensures gpg and Prysm signing key are present" "FAIL"
fi

if grep -Fq "prysmaticlabs/prysm/\${tag}/prysm.sh" "$PROJECT_ROOT/test/validate_downloads.sh"; then
    record_test "validate_downloads.sh checks the pinned Prysm wrapper URL" "PASS"
else
    record_test "validate_downloads.sh checks the pinned Prysm wrapper URL" "FAIL"
fi

# Helper behavior: verify_asset_sha256 rejects a mismatch and accepts a match.
# shellcheck source=lib/common_functions.sh
source "$PROJECT_ROOT/lib/common_functions.sh"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
printf 'prysm-wrapper-fixture\n' > "$tmp_dir/asset"
good_sha="$(sha256sum "$tmp_dir/asset" | awk '{print $1}')"
if verify_asset_sha256 "$tmp_dir/asset" "$good_sha" "asset" >/dev/null 2>&1; then
    record_test "verify_asset_sha256 accepts a matching digest" "PASS"
else
    record_test "verify_asset_sha256 accepts a matching digest" "FAIL"
fi
if verify_asset_sha256 "$tmp_dir/asset" "0000000000000000000000000000000000000000000000000000000000000000" "asset" >/dev/null 2>&1; then
    record_test "verify_asset_sha256 rejects a mismatched digest" "FAIL"
else
    record_test "verify_asset_sha256 rejects a mismatched digest" "PASS"
fi

print_test_summary
