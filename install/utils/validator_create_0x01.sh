#!/bin/bash

# Eth2 Quick Start — 0x01 Validator Creation Helper
# Focused operator checklist and launcher for standard non-compounding validators.
# The script prints the checklist, shows the current local validator inventory,
# and can launch the official deposit CLI if one is available.
#
# Usage:
#   ./install/utils/validator_create_0x01.sh
#   ./install/utils/validator_create_0x01.sh --launch
#   ./scripts/eth2qs.sh validator-create-0x01 --launch

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../" && pwd)"

# shellcheck source=../../lib/common_functions.sh
source "$ROOT_DIR/lib/common_functions.sh"
# shellcheck source=../../exports.sh
if [[ -f "$ROOT_DIR/exports.sh" ]]; then
    source "$ROOT_DIR/exports.sh" 2>/dev/null || true
fi
if [[ -f "$ROOT_DIR/config/user_config.env" ]]; then
    # shellcheck source=/dev/null
    source "$ROOT_DIR/config/user_config.env" 2>/dev/null || true
fi

CRED_TYPE="0x01"
CRED_KIND="standard"

# shellcheck source=validator_create_common.sh
source "$SCRIPT_DIR/validator_create_common.sh"

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
