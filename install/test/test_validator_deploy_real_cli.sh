#!/bin/bash
# validator_deploy.sh key generation against the real ethstaker-deposit-cli
# release, on a pseudo-terminal, with throwaway keys. Downloads the binary
# (checked against the pinned sha256) unless DEPOSIT_CLI_BIN points at one.
# linux-x86_64 only.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

CLI_NAME="ethstaker_deposit-cli-f5bb1fa-linux-amd64"
CLI_URL="https://github.com/ethstaker/ethstaker-deposit-cli/releases/download/v1.4.0/$CLI_NAME.tar.gz"
CLI_SHA256="f4cf3a7144df4483530ac6f9d0748d6f606b1855cf0e4c0fe5272e94c2911d95"

if [[ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]]; then
    echo "SKIP: the pinned deposit CLI build is linux-x86_64"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
if [[ -n "${DEPOSIT_CLI_BIN:-}" ]]; then
    CLI="$DEPOSIT_CLI_BIN"
else
    curl -fsSL --retry 3 -o "$WORK/$CLI_NAME.tar.gz" "$CLI_URL"
    echo "$CLI_SHA256  $WORK/$CLI_NAME.tar.gz" | sha256sum -c -
    tar -xzf "$WORK/$CLI_NAME.tar.gz" -C "$WORK"
    CLI="$WORK/$CLI_NAME/deposit"
fi

# The script runs "<venv>/bin/python -m ethstaker_deposit ..." from the source
# tree; stand the release binary in for that interpreter.
export HOME="$WORK/home"
mkdir -p "$HOME/.ethstaker-deposit-cli-venv/bin" "$HOME/.ethstaker-deposit-cli/ethstaker_deposit/intl"
printf '#!/bin/bash\nshift 2\nexec %q "$@"\n' "$CLI" > "$HOME/.ethstaker-deposit-cli-venv/bin/python"
chmod 700 "$HOME/.ethstaker-deposit-cli-venv/bin/python"
export ETHQS_KEYSTORE_PASSWORD="throwaway-pass-123"
ADDRESS="0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"

# Plays the person at the terminal: reads the words off the screen, presses the
# keys, types the words back. Keeps them in memory only, then checks that no
# file under the output directory holds them.
cat > "$WORK/operator.py" <<'PYEOF'
import glob, json, os, pty, re, select, signal, sys, time

out, prefix = sys.argv[1], sys.argv[2]
pid, fd = pty.fork()
if pid == 0:
    os.environ['TERM'] = 'dumb'
    os.execv('/bin/bash', ['bash'] + sys.argv[3:])
screen, words, typed = '', None, False
end, last = time.time() + 90, time.time()
while time.time() < end:
    if select.select([fd], [], [], 0.5)[0]:
        try:
            chunk = os.read(fd, 4096)
        except OSError:
            break
        if not chunk:
            break
        screen += re.sub(r'\x1b\[[0-9;]*[A-Za-z]', '', chunk.decode('utf-8', 'replace'))
        last = time.time()
    idle = time.time() - last
    if not words:
        found = re.search(r'^\s*((?:[a-z]+ ){23}[a-z]+)\s*$', screen, re.M)
        words = found and found.group(1)
    if words and not typed and 'Please type your mnemonic' in screen:
        os.write(fd, words.encode() + b'\n')
        typed, screen = True, ''
    elif words and 'Press any key' in screen and idle > 1:
        os.write(fd, b'\n')
        screen = screen.replace('Press any key', '')
else:
    os.killpg(pid, signal.SIGKILL)
    sys.exit('the key generation never finished (words seen: %s)' % bool(words))
code = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
assert code == 0, 'validator_deploy.sh exited %d' % code
assert typed, 'the words were never shown for confirmation'
data = glob.glob(out + '/validator_keys/deposit_data*.json')
assert len(data) == 1, data
got = [r['withdrawal_credentials'][:2] for r in json.load(open(data[0]))]
assert got == [prefix], 'wanted 0x%s, got %s' % (prefix, got)
for root, _, names in os.walk(out):
    for name in names:
        with open(os.path.join(root, name), 'rb') as fh:
            assert words.encode() not in fh.read(), 'mnemonic saved in ' + name
PYEOF

deploy() {
    local type="$1" out="$2"
    python3 "$WORK/operator.py" "$out" "${type#0x}" "$PROJECT_ROOT/install/utils/validator_deploy.sh" \
        --num-validators 1 --withdrawal-type "$type" --withdrawal-address "$ADDRESS" \
        --output-dir "$out" --non-interactive
}

# shellcheck disable=SC2317
test_0x01_makes_0x01() {
    deploy 0x01 "$WORK/regular"
}

# shellcheck disable=SC2317
test_0x02_makes_0x02() {
    deploy 0x02 "$WORK/compounding"
}

# shellcheck disable=SC2317
test_without_a_terminal_nothing_is_generated() {
    local rc=0 output
    output="$("$PROJECT_ROOT/install/utils/validator_deploy.sh" --num-validators 1 \
        --withdrawal-type 0x01 --withdrawal-address "$ADDRESS" \
        --output-dir "$WORK/piped" --non-interactive </dev/null 2>&1)" || rc=$?
    [[ $rc -ne 0 ]]
    grep -q "nothing was generated" <<<"$output"
    [[ -z "$(find "$WORK/piped" -type f)" ]]
}

run_test "asking for 0x01 makes 0x01 and saves no words" test_0x01_makes_0x01
run_test "asking for 0x02 makes 0x02 and saves no words" test_0x02_makes_0x02
run_test "without a terminal nothing is generated" test_without_a_terminal_nothing_is_generated

print_summary
