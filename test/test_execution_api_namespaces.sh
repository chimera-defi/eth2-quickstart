#!/bin/bash
# Execution-client JSON-RPC namespace parity test.
# Default HTTP namespaces must be exactly the eth/net/web3 set the other clients
# expose, with no admin/debug/personal (or other privileged) namespaces.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_PREFIX="EXEC-API"
# shellcheck source=lib/test_utils.sh
source "$SCRIPT_DIR/lib/test_utils.sh"

EXEC_DIR="$PROJECT_ROOT/install/execution"
BESU_CONFIG="$PROJECT_ROOT/configs/besu/besu_base.toml"
NETHERMIND_CONFIG="$PROJECT_ROOT/configs/nethermind/nethermind_base.cfg"
NIMBUS_ETH1_CONFIG="$PROJECT_ROOT/configs/nimbus/nimbus_eth1_base.toml"
ETHREX_CONFIG="$PROJECT_ROOT/configs/ethrex/ethrex_base.toml"

ALLOWED=" eth net web3 "

normalize_list() {
    local raw="$1" token out=""
    raw="${raw//[\[\]\"]/}"
    raw="${raw//,/ }"
    for token in $raw; do
        token="$(printf '%s' "$token" | tr '[:upper:]' '[:lower:]')"
        [[ -n "$token" ]] && out+="$token "
    done
    printf '%s' "$out"
}

check_namespaces() {
    local client="$1" label="$2" raw="$3" ns norm bad="" missing=""
    norm="$(normalize_list "$raw")"
    for ns in $norm; do
        [[ "$ALLOWED" == *" $ns "* ]] || bad+="$ns "
    done
    for ns in eth net web3; do
        [[ "$norm" == *"$ns "* ]] || missing+="$ns "
    done
    if [[ -n "$bad" || -n "$missing" ]]; then
        record_test "$client $label namespaces (${norm:-<empty>})" "FAIL"
        [[ -n "$bad" ]] && log_error "$client $label exposes privileged namespace(s): $bad"
        [[ -n "$missing" ]] && log_error "$client $label missing required namespace(s): $missing"
        return 1
    fi
    record_test "$client $label namespaces ($norm)" "PASS"
}

extract_flag_api() {
    local file="$1" flag="$2"
    grep -oE "${flag}[= ][^ ]+" "$file" | head -n1 |
        sed -E "s/^${flag}[= ]+//; s/^\\\\?\"//; s/\\\\?\"\$//"
}

# Geth: both HTTP and WS namespace lists.
check_namespaces "geth" "http" "$(extract_flag_api "$EXEC_DIR/geth.sh" '\-\-http\.api')"
check_namespaces "geth" "ws" "$(extract_flag_api "$EXEC_DIR/geth.sh" '\-\-ws\.api')"

# Reth: HTTP namespace list.
check_namespaces "reth" "http" "$(extract_flag_api "$EXEC_DIR/reth.sh" '\-\-http\.api')"

# Besu: HTTP and WS lists live in the base config.
check_namespaces "besu" "http" "$(sed -n 's/^rpc-http-api=//p' "$BESU_CONFIG" | tr -d '[]"')"
check_namespaces "besu" "ws" "$(sed -n 's/^rpc-ws-api=//p' "$BESU_CONFIG" | tr -d '[]"')"

# Nethermind: EnabledModules in the base config and the generated custom config.
check_namespaces "nethermind" "base http" \
    "$(sed -n 's/.*"EnabledModules"[[:space:]]*:[[:space:]]*\[//p' "$NETHERMIND_CONFIG" | head -n1 | sed 's/\].*//')"
check_namespaces "nethermind" "installer http" \
    "$(sed -n 's/.*"EnabledModules"[[:space:]]*:[[:space:]]*\[//p' "$EXEC_DIR/nethermind.sh" | head -n1 | sed 's/\].*//')"

# Nimbus-eth1 and Ethrex do not emit an explicit RPC namespace allowlist; make sure
# neither installer nor base config selects a privileged namespace.
check_no_privileged_api_selection() {
    local client="$1" file hits selected=0
    shift
    for file in "$@"; do
        hits="$(grep -nEi '(rpc-api|http\.api|http-api|rpc_http_api|enabled.?modules)' "$file" |
            grep -v '^[0-9]*:[[:space:]]*#' || true)"
        [[ -n "$hits" ]] && selected=1
        if [[ -n "$hits" ]] && printf '%s\n' "$hits" | grep -Eiq 'admin|debug|personal|engine|auth'; then
            record_test "$client api selection" "FAIL"
            log_error "$client selects a privileged RPC namespace in $(basename "$file")"
            return 1
        fi
    done
    # No namespace allowlist key exists in these files, so nothing was verified.
    if (( selected == 0 )); then
        record_test "$client api selection" "SKIP"
        return 0
    fi
    record_test "$client api selection" "PASS"
}

check_no_privileged_api_selection "nimbus_eth1" \
    "$EXEC_DIR/nimbus_eth1.sh" "$NIMBUS_ETH1_CONFIG"
check_no_privileged_api_selection "ethrex" \
    "$EXEC_DIR/ethrex.sh" "$ETHREX_CONFIG"

# Erigon: render the generated config block with the real installer code, then
# verify both the default and an explicit override.
render_erigon_api() {
    local api="$1" dir="$2" block
    block="$dir/render.sh"
    mkdir -p "$dir/erigon"
    cat > "$block" <<'RENDER'
set -Eeuo pipefail
ERIGON_DIR="$1"
ERIGON_HTTP_API="$2"
log_info() { :; }
RENDER
    sed -n '/^# Create Erigon configuration/,/^EOF$/p' "$EXEC_DIR/erigon.sh" >> "$block"
    bash "$block" "$dir/erigon" "$api" >/dev/null
    sed -n 's/^http\.api:[[:space:]]*//p' "$dir/erigon/config.yaml"
}

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/exec-api.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

check_namespaces "erigon" "http default" "$(render_erigon_api "" "$TMP_DIR/default")"

# shellcheck disable=SC2016
ERIGON_EXPORT_DEFAULT="$(env ERIGON_HTTP_API= bash -c 'source "$1"; printf "%s" "$ERIGON_HTTP_API"' _ "$PROJECT_ROOT/exports.sh")"
check_namespaces "erigon" "exports default" "$ERIGON_EXPORT_DEFAULT"

if render_erigon_api "eth,net,web3,debug" "$TMP_DIR/override" | grep -q '"debug"'; then
    record_test "erigon honors ERIGON_HTTP_API override" "PASS"
else
    record_test "erigon honors ERIGON_HTTP_API override" "FAIL"
fi

print_test_summary
