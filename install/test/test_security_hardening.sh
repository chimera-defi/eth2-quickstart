#!/bin/bash
# Security regression tests for file extraction, secrets handling, and safe temp files.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=../../lib/common_functions.sh
source "$PROJECT_ROOT/lib/common_functions.sh"

test_count=0
pass_count=0
fail_count=0

run_test() {
    local test_name="$1"
    local test_func="$2"
    test_count=$((test_count + 1))
    echo ""
    echo "=== Test $test_count: $test_name ==="
    local _rc _e_was=0
    [[ $- == *e* ]] && _e_was=1
    set +e
    ( set -euo pipefail; "$test_func" )
    _rc=$?
    [[ $_e_was -eq 1 ]] && set -e
    if [[ $_rc -eq 0 ]]; then
        echo "PASS: $test_name"
        pass_count=$((pass_count + 1))
    else
        echo "FAIL: $test_name"
        fail_count=$((fail_count + 1))
    fi
}

test_extract_archive_rejects_tar_path_traversal() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp" <<'PY'
import io, sys, tarfile
root = sys.argv[1]
with tarfile.open(root + "/evil.tar.gz", "w:gz") as tf:
    data = b"escaped\n"
    info = tarfile.TarInfo("../escaped_tar")
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
PY
    if extract_archive "$tmp/evil.tar.gz" "$tmp/dest" >/dev/null 2>&1; then
        echo "extract_archive accepted a tar with ../ member"
        return 1
    fi
    if [[ -e "$tmp/escaped_tar" ]]; then
        echo "tar path traversal wrote outside destination"
        return 1
    fi
}

test_extract_archive_rejects_zip_path_traversal() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp" <<'PY'
import sys, zipfile
root = sys.argv[1]
with zipfile.ZipFile(root + "/evil.zip", "w") as zf:
    zf.writestr("../escaped_zip", "escaped\n")
PY
    if extract_archive "$tmp/evil.zip" "$tmp/dest" >/dev/null 2>&1; then
        echo "extract_archive accepted a zip with ../ member"
        return 1
    fi
    if [[ -e "$tmp/escaped_zip" ]]; then
        echo "zip path traversal wrote outside destination"
        return 1
    fi
}

test_extract_archive_still_extracts_safe_archives() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest" "$tmp/src/pkg"
    printf 'ok\n' > "$tmp/src/pkg/file.txt"
    python3 - "$tmp" <<'PY'
import sys, zipfile
root = sys.argv[1]
with zipfile.ZipFile(root + "/safe.zip", "w") as zf:
    zf.write(root + "/src/pkg/file.txt", "pkg/file.txt")
PY
    extract_archive "$tmp/safe.zip" "$tmp/dest" >/dev/null 2>&1
    [[ -f "$tmp/dest/pkg/file.txt" ]]
}

echo "=========================================="
echo "Security Hardening Test Suite"
echo "=========================================="

run_test "extract_archive rejects tar path traversal" test_extract_archive_rejects_tar_path_traversal
run_test "extract_archive rejects zip path traversal" test_extract_archive_rejects_zip_path_traversal
run_test "extract_archive still extracts safe zip archives" test_extract_archive_still_extracts_safe_archives

echo ""
echo "=========================================="
echo "Test Summary"
echo "=========================================="
echo "Total tests: $test_count"
echo "Passed: $pass_count"
echo "Failed: $fail_count"

if [[ $fail_count -eq 0 ]]; then
    echo ""
    echo "All tests passed!"
    exit 0
fi
exit 1
