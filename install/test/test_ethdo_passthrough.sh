#!/bin/bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLI="$ROOT_DIR/scripts/eth2qs.sh"
TMP_BIN="$(mktemp -d)"
trap 'rm -rf "$TMP_BIN"' EXIT

out="$("$CLI" "do" --help)"
grep -q "validator status" <<<"$out"
grep -q "https://github.com/wealdtech/ethdo" <<<"$out"
"$CLI" "do" -h | grep -q "chain status"
"$CLI" "do" | grep -q "node info"

if err="$(PATH="/usr/bin:/bin" "$CLI" "do" chain status 2>&1)"; then
    echo "FAIL: expected non-zero when ethdo missing" >&2; exit 1
fi
grep -q "go install github.com/wealdtech/ethdo@latest" <<<"$err"

cat >"$TMP_BIN/ethdo" <<'EOF'
#!/bin/bash
printf 'ETHDO_ARGS:%s\n' "$*"
EOF
chmod +x "$TMP_BIN/ethdo"

got="$(PATH="$TMP_BIN:/usr/bin:/bin" "$CLI" "do" validator status --validators=1 --connection=http://127.0.0.1:5052)"
[[ "$got" == "ETHDO_ARGS:validator status --validators=1 --connection=http://127.0.0.1:5052" ]]
echo "PASS: ethdo_passthrough smoke tests"
