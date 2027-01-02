#!/bin/bash
# Regression test: every third-party GitHub Action must be pinned to a full
# commit SHA (with optional version comment), never a mutable tag.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

failed=0
while IFS= read -r file; do
    while IFS= read -r line; do
        ref="$(printf '%s\n' "$line" | sed -nE 's/^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*([^[:space:]#]+).*/\1/p')"
        [[ -z "$ref" ]] && continue
        [[ "$ref" == ./* ]] && continue
        if [[ ! "$ref" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}$ ]]; then
            echo "[ERROR] mutable or malformed action pin in ${file#"$PROJECT_ROOT"/}: $ref" >&2
            failed=1
        fi
    done < <(grep -E '^[[:space:]]*-?[[:space:]]*uses:' "$file" || true)
done < <(find "$PROJECT_ROOT/.github/workflows" "$PROJECT_ROOT/.github/actions" -type f \( -name '*.yml' -o -name '*.yaml' \) | sort)

if [[ $failed -ne 0 ]]; then
    echo "[ERROR] workflow action pin check failed" >&2
    exit 1
fi
echo "[INFO] all third-party GitHub Actions are pinned to full commit SHAs"
