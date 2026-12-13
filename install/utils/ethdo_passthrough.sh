#!/bin/bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../exports.sh
source "$SCRIPT_DIR/../../exports.sh"
# shellcheck source=../../lib/common_functions.sh
source "$SCRIPT_DIR/../../lib/common_functions.sh"

usage() {
    cat <<'EOF'
Usage: eth2qs.sh do <ethdo-args...>

Common ethdo commands:
  validator status --validators=<idx> --connection=http://127.0.0.1:5052
  validator exit --validators=<idx> --connection=http://127.0.0.1:5052
  chain status --connection=http://127.0.0.1:5052
  node info --connection=http://127.0.0.1:5052

Full docs: https://github.com/wealdtech/ethdo
EOF
}

if [[ $# -eq 0 ]] || [[ "$1" == "--help" ]] || [[ "$1" == "-h" ]]; then
    usage
    exit 0
fi

if ! command -v ethdo >/dev/null 2>&1; then
    log_error "ethdo is not installed. Install with: go install github.com/wealdtech/ethdo@latest" >&2
    exit 1
fi

exec ethdo "$@"
