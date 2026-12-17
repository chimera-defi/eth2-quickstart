#!/bin/bash

# Service Refresh Script
# Restarts Ethereum client services
# Usage: ./refresh.sh [--smart]
# Default: restarts the full stack without stopping first
# --smart: only executes allowlisted targeted restarts from repair preview

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$PROJECT_ROOT" || exit 1
source "$PROJECT_ROOT/lib/common_functions.sh"

if [[ $# -gt 0 ]]; then
    case "$1" in
        --smart)
            if [[ $# -ne 1 ]]; then
                echo "Error: --smart does not take additional arguments" >&2
                exit 2
            fi
            log_info "Running smart repair workflow..."
            REPAIR_SKIP_POST_STATS=true "$PROJECT_ROOT/install/utils/repair.sh" --apply --confirm
            ;;
        --help|-h)
            cat <<'EOF'
Usage: ./refresh.sh [--smart]
  --smart    Only execute allowlisted targeted restarts from repair preview
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Usage: ./refresh.sh [--smart]" >&2
            exit 2
            ;;
    esac
else
    log_info "Refreshing all Ethereum services..."
    restart_all_services
fi

log_info "Running system stats..."
"$PROJECT_ROOT/install/utils/stats.sh"
