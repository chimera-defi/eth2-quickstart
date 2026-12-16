#!/bin/bash
# Regression test: the full devnet mock rehearsal is deterministic and the
# committed transcript (eth2qs_rehearsal.txt) matches a fresh mock-only run.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT="$(mktemp)"
trap 'rm -f "$OUT"' EXIT

for cmd in python3 curl rsync; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "SKIP: $cmd not installed" >&2
        exit 0
    fi
done

if ! bash "$ROOT/test/rehearsal/run_rehearsal.sh" "$OUT" >/dev/null; then
    echo "FAIL: rehearsal did not complete" >&2
    exit 1
fi

if ! diff -u "$ROOT/eth2qs_rehearsal.txt" "$OUT"; then
    echo "FAIL: eth2qs_rehearsal.txt is stale; rerun test/rehearsal/run_rehearsal.sh" >&2
    exit 1
fi
echo "PASS: rehearsal transcript matches eth2qs_rehearsal.txt"
