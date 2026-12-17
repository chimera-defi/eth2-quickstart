#!/bin/bash
# Regression test: the full devnet mock rehearsal is deterministic and the
# committed transcript (eth2qs_rehearsal.txt) matches a fresh mock-only run.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OUT="$(mktemp)"
ERR="$(mktemp)"
trap 'rm -f "$OUT" "$ERR"' EXIT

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

BAD_OUT="$ROOT/.nonexistent-transcript-dir-$$/out.txt"
if bash "$ROOT/test/rehearsal/run_rehearsal.sh" "$BAD_OUT" >"$ERR" 2>&1; then
    echo "FAIL: rehearsal reported success for a missing output directory" >&2
    exit 1
fi
if grep -qF "wrote " "$ERR"; then
    echo "FAIL: rehearsal claimed it wrote the transcript for a missing directory: $(cat "$ERR")" >&2
    exit 1
fi
echo "PASS: missing transcript output directory fails without claiming success"
