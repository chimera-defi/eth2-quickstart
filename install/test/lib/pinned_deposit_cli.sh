# shellcheck shell=bash
# The real ethstaker-deposit-cli 1.4.0 release for tests, checked against its
# pinned sha256. linux-x86_64 only.

PINNED_CLI_NAME="ethstaker_deposit-cli-f5bb1fa-linux-amd64"
PINNED_CLI_URL="https://github.com/ethstaker/ethstaker-deposit-cli/releases/download/v1.4.0/$PINNED_CLI_NAME.tar.gz"
PINNED_CLI_SHA256="f4cf3a7144df4483530ac6f9d0748d6f606b1855cf0e4c0fe5272e94c2911d95"

# pinned_deposit_cli <work-dir>: sets CLI to DEPOSIT_CLI_BIN, or to the
# downloaded release. Exits 0 with SKIP on other platforms.
pinned_deposit_cli() {
    local work="$1"
    if [[ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]]; then
        echo "SKIP: the pinned deposit CLI build is linux-x86_64"
        exit 0
    fi
    if [[ -n "${DEPOSIT_CLI_BIN:-}" ]]; then
        # shellcheck disable=SC2034  # read by the sourcing test
        CLI="$DEPOSIT_CLI_BIN"
        return
    fi
    curl -fsSL --retry 3 -o "$work/$PINNED_CLI_NAME.tar.gz" "$PINNED_CLI_URL"
    echo "$PINNED_CLI_SHA256  $work/$PINNED_CLI_NAME.tar.gz" | sha256sum -c -
    tar -xzf "$work/$PINNED_CLI_NAME.tar.gz" -C "$work"
    # shellcheck disable=SC2034  # read by the sourcing test
    CLI="$work/$PINNED_CLI_NAME/deposit"
}
