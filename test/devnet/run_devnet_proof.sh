#!/bin/bash
# Local devnet proof: 0x00 -> 0x01 -> 0x02 with eth2-quickstart scripts.
# One command from scratch:  bash test/devnet/run_devnet_proof.sh
# EL=nethermind bash test/devnet/run_devnet_proof.sh runs Nethermind instead of geth (default).
# Throwaway mnemonic; every listener is on 127.0.0.1; nothing touches a public chain.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="${WORK:-/tmp/eth2qs-devnet-proof}"
export HOME="$WORK/home"
TOOLS="$WORK/tools"
DEVNET="$HOME/devnet"
export PATH="$HOME/bin:$TOOLS:$PATH"

# Geth publishes a PGP .asc, not a sha256; this is the sha256 of the official
# geth-linux-amd64-1.17.12-d3ba1c85.tar.gz tarball fetched below.
GETH_SHA256="c84243530124d1c155a1e66d534c343f2cb07d8ead69f962abe0c0107e6a9f8f"
GETH_URL="https://gethstore.blob.core.windows.net/builds/geth-linux-amd64-1.17.12-d3ba1c85.tar.gz"
EL="${EL:-geth}" # execution client: geth or nethermind
case "$EL" in geth|nethermind) ;; *) echo "EL must be geth or nethermind, not $EL"; exit 2 ;; esac
# sha256 of the linux-x64 zip on github.com/NethermindEth/nethermind/releases/tag/2.3.0
NETHERMIND_SHA256="be8eb5b61df7f2fa9d8768ce8f412de9c12afb24f3484a44ff824ed9d3c4bfe1"
NETHERMIND_URL="https://github.com/NethermindEth/nethermind/releases/download/2.3.0/nethermind-2.3.0-8b187c8c-linux-x64.zip"
PRYSM_VER="v7.5.0"
DEPOSIT_URL="https://github.com/ethstaker/ethstaker-deposit-cli/releases/download/v1.4.0/ethstaker_deposit-cli-f5bb1fa-linux-amd64.tar.gz"
DEPOSIT_SHA="f4cf3a7144df4483530ac6f9d0748d6f606b1855cf0e4c0fe5272e94c2911d95"
FOUNDRY_URL="https://github.com/foundry-rs/foundry/releases/download/v1.11.0/foundry_v1.11.0_linux_amd64.tar.gz"
FOUNDRY_SHA="efd0d8fedb6d8d07c33a66ce3743fe146b63d5f7f673f3e5b77538a0e9088b99"
WITHDRAWAL_ADDR="0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"
# The two keys below are Anvil's published test keys.
WITHDRAWAL_PK="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
WRONG_PK="0x59c6995e998f97a5a0044966f0945389e3dae6d7a2d4f42d7b622c9f8d25a5a5"
CONTRACT="0x0000bbddc7ce488642fb579f8b00f3a590007251" # EIP-7251 predeploy; lowercase passes validator_manage.sh's mainnet-only guard
PIDS=()
cleanup() {
  # prysm.sh runs the binary as its child, so stop the children first.
  for pid in "${PIDS[@]}"; do pkill -P "$pid" 2>/dev/null || true; kill "$pid" 2>/dev/null || true; done
  wait "${PIDS[@]}" 2>/dev/null || true
}
trap cleanup EXIT

mkdir -p "$TOOLS" "$HOME/secrets" "$HOME/bin" "$HOME/prysm/dist" "$HOME/.eth2validators" "$DEVNET"
chmod 700 "$HOME/secrets"
cd "$TOOLS"

fetch() { curl -fsSL "$1" -o "$2"; }
verify_sha() { echo "$2  $1" | sha256sum -c -; }

# --- official binaries, checksum-verified ---
[ -f geth.tar.gz ] || fetch "$GETH_URL" geth.tar.gz
verify_sha geth.tar.gz "$GETH_SHA256"
[ -x geth-linux-amd64-1.17.12-d3ba1c85/geth ] || tar xzf geth.tar.gz
GETH="$TOOLS/geth-linux-amd64-1.17.12-d3ba1c85/geth"

if [ "$EL" = nethermind ]; then
  [ -f nethermind.zip ] || fetch "$NETHERMIND_URL" nethermind.zip
  verify_sha nethermind.zip "$NETHERMIND_SHA256"
  [ -x nethermind/nethermind ] || { python3 -m zipfile -e nethermind.zip nethermind; chmod +x nethermind/nethermind; }
fi

[ -f deposit.tar.gz ] || fetch "$DEPOSIT_URL" deposit.tar.gz
verify_sha deposit.tar.gz "$DEPOSIT_SHA"
[ -x ethstaker_deposit-cli-f5bb1fa-linux-amd64/deposit ] || tar xzf deposit.tar.gz
DEPOSIT="$TOOLS/ethstaker_deposit-cli-f5bb1fa-linux-amd64/deposit"

[ -f foundry.tar.gz ] || fetch "$FOUNDRY_URL" foundry.tar.gz
verify_sha foundry.tar.gz "$FOUNDRY_SHA"
[ -x cast ] || tar xzf foundry.tar.gz

for proc in beacon-chain validator prysmctl; do
  file="$proc-$PRYSM_VER-linux-amd64"
  if [ ! -x "$HOME/prysm/dist/$file" ]; then
    fetch "https://github.com/prysmaticlabs/prysm/releases/download/$PRYSM_VER/$file" "$HOME/prysm/dist/$file"
    fetch "https://github.com/prysmaticlabs/prysm/releases/download/$PRYSM_VER/$file.sha256" "$HOME/prysm/dist/$file.sha256"
    ( cd "$HOME/prysm/dist" && sha256sum -c "$file.sha256" )
    chmod +x "$HOME/prysm/dist/$file"
  fi
done
[ -x "$HOME/prysm/prysm.sh" ] || fetch "https://raw.githubusercontent.com/prysmaticlabs/prysm/$PRYSM_VER/prysm.sh" "$HOME/prysm/prysm.sh"
chmod +x "$HOME/prysm/prysm.sh"
# Hashes were verified above; skip the wrapper's gpg dependency in this harness.
export USE_PRYSM_VERSION="$PRYSM_VER" PRYSM_ALLOW_UNVERIFIED_BINARIES=1

# --- devnet harness shims: systemd units + deposit wrapper ---
cat > "$HOME/bin/systemctl" <<EOF
#!/bin/bash
if [ "\$1" = "show" ]; then
  case "\$2" in
    validator) echo "{ path=$HOME/prysm/prysm.sh ; argv[]=$HOME/prysm/prysm.sh validator ; }" ;;
    cl) echo "{ path=$HOME/prysm/prysm.sh ; argv[]=$HOME/prysm/prysm.sh beacon-chain ; }" ;;
  esac
fi
EOF
chmod +x "$HOME/bin/systemctl"

printf '%s\n' "$(python3 -c 'import secrets;print(secrets.token_hex(32))')" > "$HOME/secrets/jwt.hex"
echo -n "devnetwalletpass123" > "$HOME/secrets/pass.txt"
echo -n "devnetpassword123" > "$HOME/secrets/accountpass.txt"
chmod 600 "$HOME"/secrets/*

# --- 64 genesis validators, 0x00 credentials ---
# ethstaker-deposit-cli v1.4.0's CLI requires a withdrawal address (it creates
# only 0x01/0x02); it cannot emit 0x00 deposit data.  We use the same v1.4.0
# package's CredentialList with hex_withdrawal_address=None to sign 0x00
# deposits, and the real CLI binary for all BLS-to-execution-change signing.
$DEPOSIT --language english generate-mnemonic --mnemonic_language english --output_file "$DEVNET/mnemonic.txt" >/dev/null
chmod 600 "$DEVNET/mnemonic.txt"
cp "$DEVNET/mnemonic.txt" "$DEVNET/mnemonic600.txt"; chmod 600 "$DEVNET/mnemonic600.txt"
if [ ! -d "$WORK/py/.venv" ]; then
  mkdir -p "$WORK/py"; ( cd "$WORK/py" && uv init --bare --python 3.12 >/dev/null 2>&1 && uv add "git+https://github.com/ethstaker/ethstaker-deposit-cli@v1.4.0" >/dev/null )
  curl -fsSL https://github.com/ethstaker/ethstaker-deposit-cli/archive/refs/tags/v1.4.0.tar.gz -o "$WORK/depcli.tar.gz"
  tar xzf "$WORK/depcli.tar.gz" -C "$WORK"
  cp -r "$WORK/ethstaker-deposit-cli-1.4.0/ethstaker_deposit/intl/en" "$WORK/py/.venv/lib/"python*/site-packages/ethstaker_deposit/intl/
fi
cat > "$WORK/py/gen_deposits.py" <<'PY'
import sys, time, os, hashlib
from ethstaker_deposit.credentials import CredentialList
from ethstaker_deposit.settings import BaseChainSetting
from ethstaker_deposit.utils.constants import ETH2GWEI
from ethstaker_deposit.utils.ssz import DepositMessage, DepositData, compute_deposit_domain, compute_signing_root
from ethstaker_deposit.utils.export_data import export_deposit_data_json
from ethstaker_deposit.settings import DEPOSIT_CLI_VERSION
from py_ecc.bls import G2ProofOfPossession as bls

Devnet = BaseChainSetting(NETWORK_NAME='devnet', GENESIS_FORK_VERSION=bytes.fromhex('20000099'), EXIT_FORK_VERSION=bytes.fromhex('40000099'))

def build(c):
    wc = b'\x00' + hashlib.sha256(c.withdrawal_pk).digest()[1:]
    dm = DepositMessage(pubkey=c.signing_pk, withdrawal_credentials=wc, amount=c.amount)
    sr = compute_signing_root(dm, compute_deposit_domain(fork_version=Devnet.GENESIS_FORK_VERSION))
    dd = DepositData(pubkey=c.signing_pk, withdrawal_credentials=wc, amount=c.amount, signature=bls.Sign(c.signing_sk, sr))
    d = dd.as_dict()
    d.update({'deposit_message_root': dm.hash_tree_root, 'deposit_data_root': dd.hash_tree_root,
              'fork_version': Devnet.GENESIS_FORK_VERSION, 'network_name': 'devnet', 'deposit_cli_version': DEPOSIT_CLI_VERSION})
    return d

def main():
    mnemonic_path, folder, password = sys.argv[1:4]
    os.makedirs(folder, exist_ok=True)
    creds = CredentialList.from_mnemonic(
        mnemonic=open(mnemonic_path).read().strip(), mnemonic_password='', num_keys=64,
        amounts=[Devnet.MIN_ACTIVATION_AMOUNT * ETH2GWEI] * 64, chain_setting=Devnet,
        start_index=0, hex_withdrawal_address='0x0000000000000000000000000000000000000000', compounding=False)
    ts = time.time()
    creds.export_keystores(password=password, folder=folder, timestamp=ts)
    export_deposit_data_json(folder, ts, [build(c) for c in creds.credentials])

if __name__ == '__main__':
    main()
PY
rm -rf "$DEVNET/deposits"; mkdir -p "$DEVNET/deposits"
( cd "$WORK/py" && uv run python gen_deposits.py "$DEVNET/mnemonic.txt" "$DEVNET/deposits" devnetpassword123 >/dev/null )

# --- EL genesis from hoodi dumpgenesis: new chainId, Prague at 0, funded account ---
"$GETH" --hoodi dumpgenesis > "$WORK/hoodi.json"
python3 - "$WORK/hoodi.json" "$DEVNET/genesis.json" "$WITHDRAWAL_ADDR" <<'PY'
import json, sys, time
src, dst, addr = sys.argv[1:4]
g = json.load(open(src))
g['config']['chainId'] = 424242
g['config']['pragueTime'] = 0
for k in ['osakaTime', 'bpo1Time', 'bpo2Time', 'amsterdamTime']:
    g['config'].pop(k, None)
for k in ['bpo1', 'bpo2']:
    g['config'].get('blobSchedule', {}).pop(k, None)
g['config']['depositContractAddress'] = '0x00000000219ab540356cbb839cbe05303d7705fa'
g['alloc'][addr] = {'balance': '1000000000000000000000000'}
g['baseFeePerGas'] = '0x3b9aca00'; g['excessBlobGas'] = '0x0'; g['blobGasUsed'] = '0x0'
g['difficulty'] = '0x0'; g['nonce'] = '0x0000000000000000'
g['timestamp'] = hex(int(time.time()) + 10)
json.dump(g, open(dst, 'w'), indent=1)
PY

# Mainnet preset (the official binary has mainnet fieldparams), overridden for devnet.
cat > "$DEVNET/config.yaml" <<'EOF'
CONFIG_NAME: 'devnet'
MIN_GENESIS_ACTIVE_VALIDATOR_COUNT: 64
MIN_GENESIS_TIME: 0
GENESIS_FORK_VERSION: 0x20000099
GENESIS_DELAY: 0
ALTAIR_FORK_VERSION: 0x21000099
ALTAIR_FORK_EPOCH: 0
BELLATRIX_FORK_VERSION: 0x22000099
BELLATRIX_FORK_EPOCH: 0
CAPELLA_FORK_VERSION: 0x23000099
CAPELLA_FORK_EPOCH: 0
DENEB_FORK_VERSION: 0x24000099
DENEB_FORK_EPOCH: 0
ELECTRA_FORK_VERSION: 0x25000099
ELECTRA_FORK_EPOCH: 0
FULU_FORK_VERSION: 0x26000099
FULU_FORK_EPOCH: 1
GLOAS_FORK_VERSION: 0x27000099
GLOAS_FORK_EPOCH: 18446744073709551615
HEZE_FORK_VERSION: 0x28000099
HEZE_FORK_EPOCH: 18446744073709551615
SECONDS_PER_SLOT: 3
SLOT_DURATION_MS: 3000
MIN_VALIDATOR_WITHDRAWABILITY_DELAY: 1
SHARD_COMMITTEE_PERIOD: 4
MIN_PER_EPOCH_CHURN_LIMIT_ELECTRA: 1000000000000000000
DEPOSIT_CONTRACT_ADDRESS: 0x00000000219ab540356cbb839cbe05303d7705fa
DEPOSIT_CHAIN_ID: 424242
DEPOSIT_NETWORK_ID: 424242
TERMINAL_TOTAL_DIFFICULTY: 0
EOF

# Nethermind takes a minute or more to start on a busy host; keep genesis ahead of it.
GENESIS_DELAY=10; [ "$EL" = geth ] || GENESIS_DELAY=180
"$HOME/prysm/prysm.sh" prysmctl testnet generate-genesis --chain-config-file "$DEVNET/config.yaml" \
  --deposit-json-file "$DEVNET"/deposits/deposit_data-*.json --num-validators 0 \
  --geth-genesis-json-in "$DEVNET/genesis.json" --geth-genesis-json-out "$DEVNET/genesis.json" \
  --output-ssz "$DEVNET/genesis.ssz" --fork electra --genesis-time-delay "$GENESIS_DELAY" > "$DEVNET/genesis.log" 2>&1
GVR="$(python3 -c "import json;print(json.load(open('$DEVNET/genesis.json'))['config'].get('genesisValidatorsRoot',''))" 2>/dev/null || true)"

cat > "$HOME/bin/deposit" <<EOF
#!/bin/bash
ARGS=()
for a in "\$@"; do
  # The deposit CLI has no chain called devnet; the setting added below decides the signing domain.
  [ "\$a" = "--chain=devnet" ] && a="--chain=mainnet"
  ARGS+=("\$a")
done
for a in "\$@"; do
  if [ "\$a" = "generate-bls-to-execution-change" ]; then
    ARGS+=(--devnet_chain_setting='{"network_name":"devnet","genesis_fork_version":"0x20000099","exit_fork_version":"0x40000099","genesis_validator_root":"$(curl -sS http://127.0.0.1:3500/eth/v1/beacon/genesis | jq -r .data.genesis_validators_root 2>/dev/null || echo 0x0000000000000000000000000000000000000000000000000000000000000000)","multiplier":1,"min_activation_amount":32,"min_deposit_amount":1}')
  fi
done
exec "$DEPOSIT" "\${ARGS[@]}"
EOF
# The wrapper needs the genesis root once the beacon node is up; rewritten after startup.

# --- start the execution client + Prysm ---
rpc() { curl -sS -H 'content-type: application/json' -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":$2}" http://127.0.0.1:8545 | jq -r .result; }
wait_rpc() { for _ in $(seq 1 150); do rpc eth_chainId '[]' >/dev/null 2>&1 && return 0; sleep 2; done; echo "FAIL: no JSON-RPC from the execution client"; return 1; }
genesis_hash() { rpc eth_getBlockByNumber '["0x0",false]' | jq -r .hash; }
"$GETH" --datadir "$DEVNET/gethdata" init "$DEVNET/genesis.json" > "$DEVNET/geth_init.log" 2>&1
# geth has no flag for the peer-to-peer listen address; a config file keeps it on localhost.
printf '[Node.P2P]\nListenAddr = "127.0.0.1:30303"\n' > "$DEVNET/geth.toml"
"$GETH" --config "$DEVNET/geth.toml" --datadir "$DEVNET/gethdata" --networkid 424242 --http --http.addr 127.0.0.1 --http.port 8545 \
  --http.api eth,net,web3,txpool --authrpc.addr 127.0.0.1 --authrpc.port 8551 \
  --authrpc.jwtsecret "$HOME/secrets/jwt.hex" --nodiscover --maxpeers 0 --syncmode full --cache 512 \
  --miner.gasprice 1 > "$DEVNET/geth.log" 2>&1 &
PIDS+=($!); GETH_PID=$!
sleep 2

if [ "$EL" = nethermind ]; then
  # geth only supplies the reference genesis hash here, then makes way for Nethermind.
  wait_rpc
  GETH_GENESIS="$(genesis_hash)"
  kill "$GETH_PID"; wait "$GETH_PID" || true
  PIDS=()
  # Nethermind loads the geth-style genesis.json itself but wants 0x on the account addresses.
  python3 - "$DEVNET/genesis.json" "$DEVNET/genesis.nethermind.json" <<'PY'
import json, sys
g = json.load(open(sys.argv[1]))
g['alloc'] = {'0x' + k.removeprefix('0x'): v for k, v in g['alloc'].items()}
json.dump(g, open(sys.argv[2], 'w'), indent=1)
PY
  "$TOOLS/nethermind/nethermind" --config none --data-dir "$DEVNET/nethermind" --Init.ChainSpecPath "$DEVNET/genesis.nethermind.json" \
    --JsonRpc.Enabled true --JsonRpc.Host 127.0.0.1 --JsonRpc.Port 8545 --JsonRpc.EngineHost 127.0.0.1 --JsonRpc.EnginePort 8551 \
    --JsonRpc.JwtSecretFile "$HOME/secrets/jwt.hex" --Network.LocalIp 127.0.0.1 --Network.ExternalIp 127.0.0.1 \
    --Network.EnableExternalIpResolution false --Network.P2PPort 30303 --Network.DiscoveryPort 30303 \
    --Init.DiscoveryEnabled false --Init.PeerManagerEnabled false --Blocks.MinGasPrice 1 > "$DEVNET/nethermind.log" 2>&1 &
  PIDS+=($!)
  wait_rpc
  rpc web3_clientVersion '[]'
  NM_GENESIS="$(genesis_hash)"
  echo "genesis hash: geth $GETH_GENESIS, nethermind $NM_GENESIS"
  [[ "$GETH_GENESIS" == 0x* && "$NM_GENESIS" == "$GETH_GENESIS" ]] || { echo "FAIL: genesis hash differs"; exit 1; }
  # Pectra system contracts (EIP-2935, 4788, 7002, 7251) in the genesis block.
  for a in 0x0000F90827F1C53a10cb7A02335B175320002935 0x000F3df6D732807Ef1319fB7B8bB8522d0Beac02 \
    0x00000961Ef480Eb55e80D19ad83579A64c007002 "$CONTRACT"; do
    code="$(rpc eth_getCode "[\"$a\",\"0x0\"]")"
    [[ "$code" == 0x?* ]] || { echo "FAIL: no code at $a in genesis"; exit 1; }
    echo "system contract $a: $(( (${#code} - 2) / 2 )) bytes at block 0"
  done
fi

"$HOME/prysm/prysm.sh" beacon-chain --chain-config-file "$DEVNET/config.yaml" --genesis-state "$DEVNET/genesis.ssz" \
  --datadir "$DEVNET/beacondata" --bootstrap-node= --min-sync-peers=0 --contract-deployment-block=0 \
  --execution-endpoint=http://127.0.0.1:8551 --jwt-secret="$HOME/secrets/jwt.hex" --accept-terms-of-use \
  --rpc-host=127.0.0.1 --rpc-port=4000 --grpc-gateway-host=127.0.0.1 --grpc-gateway-port=3500 \
  --p2p-tcp-port=13000 --p2p-udp-port=12000 --p2p-local-ip=127.0.0.1 --no-discovery --suggested-fee-recipient="$WITHDRAWAL_ADDR" --disable-monitoring \
  > "$DEVNET/beacon.log" 2>&1 &
PIDS+=($!); sleep 8
for _ in $(seq 1 30); do curl -sf http://127.0.0.1:3500/eth/v1/node/health >/dev/null && break; sleep 1; done

"$HOME/prysm/prysm.sh" validator wallet create --wallet-dir "$HOME/.eth2validators/prysm-wallet-v2" \
  --keymanager-kind imported --wallet-password-file "$HOME/secrets/pass.txt" --accept-terms-of-use >/dev/null 2>&1
"$HOME/prysm/prysm.sh" validator accounts import --wallet-dir "$HOME/.eth2validators/prysm-wallet-v2" \
  --keys-dir "$DEVNET/deposits" --wallet-password-file "$HOME/secrets/pass.txt" \
  --account-password-file "$HOME/secrets/accountpass.txt" --accept-terms-of-use >/dev/null 2>&1
"$HOME/prysm/prysm.sh" validator --chain-config-file "$DEVNET/config.yaml" --beacon-rpc-provider=127.0.0.1:4000 \
  --datadir "$DEVNET/validatordata" --wallet-dir "$HOME/.eth2validators/prysm-wallet-v2" \
  --wallet-password-file "$HOME/secrets/pass.txt" --suggested-fee-recipient="$WITHDRAWAL_ADDR" \
  --graffiti=devnet --disable-monitoring --accept-terms-of-use > "$DEVNET/validator.log" 2>&1 &
PIDS+=($!)

echo "=== listening sockets ==="
ss -ltnuH | awk '{print $1, $5}' | sort -u
# Rewrite deposit wrapper with the real genesis validators root.
GVR="$(curl -sS http://127.0.0.1:3500/eth/v1/beacon/genesis | jq -r .data.genesis_validators_root)"
python3 - "$HOME/bin/deposit" "$GVR" <<'PY'
import re, sys
p, gvr = sys.argv[1:3]
s = open(p).read()
s = re.sub(r'"genesis_validator_root":"[^"]+"', f'"genesis_validator_root":"{gvr}"', s)
open(p, 'w').write(s)
PY
chmod +x "$HOME/bin/deposit"

wait_for_slot() { for _ in $(seq 1 240); do [ "$(curl -sS http://127.0.0.1:3500/eth/v1/beacon/headers/head | jq -r .data.header.message.slot)" -ge "$1" ] && return 0; sleep 3; done; return 1; }
wait_cred() { # index prefix
  for _ in $(seq 1 240); do
    c="$(curl -sS "http://127.0.0.1:3500/eth/v1/beacon/states/head/validators/$1" | jq -r .data.validator.withdrawal_credentials)"
    [[ "$c" == "$2"* ]] && { echo "$c"; return 0; }
    sleep 3
  done
  return 1
}
VWC="$ROOT/install/utils/validator_withdrawal_changes.sh"
VM="$ROOT/install/utils/validator_manage.sh"
wait_for_slot 4

export CONSOLIDATION_CHAIN=devnet CONSOLIDATION_CONTRACT="$CONTRACT"
EQ="$ROOT/scripts/eth2qs.sh"
upgrade() { "$EQ" credentials upgrade --validator-index "$@" --wait-minutes 5; }
val_field() { curl -sS "http://127.0.0.1:3500/eth/v1/beacon/states/head/validators/$1" | jq -r ".data.$2"; }
T0=$SECONDS
step() { echo "[guided +$((SECONDS - T0))s] $*"; }

echo "=== (a) guided path: credentials upgrade, validator 0 (0x00 -> 0x01 -> 0x02) ==="
step "first run, no signed change yet"
rc=0; out=$(upgrade 0 --withdrawal-address "$WITHDRAWAL_ADDR" 2>&1) || rc=$?
echo "$out"
[[ "$rc" -eq 3 ]] || { echo "FAIL: expected exit 3 (waiting), got $rc"; exit 1; }
grep 'signed with your mnemonic on an offline computer' <<< "$out" >/dev/null
step "sign the change (the offline computer's part)"
"$ROOT/install/utils/validator_list.sh" --json > "$DEVNET/inventory0.json"
mv "$ROOT/withdrawal-inventory-0.json" "$DEVNET/" # written by the first run
sign_change() { # validator index [inventory]
  "$EQ" credentials change-prepare --force-online --chain devnet --validators-json "${2:-$DEVNET/inventory0.json}" \
    --validator-index "$1" --key-index "$1" --withdrawal-address "$WITHDRAWAL_ADDR" \
    --mnemonic-file "$DEVNET/mnemonic600.txt" --out-dir "$DEVNET/changes-$1"
}
sign_change 0 "$DEVNET/withdrawal-inventory-0.json"
step "submit the change, then wait for the chain to read 0x01"
upgrade 0 --withdrawal-address "$WITHDRAWAL_ADDR" --changes-dir "$DEVNET/changes-0" --yes --own-wallet \
  > "$DEVNET/upgrade0.log" 2>&1 &
UPGRADE_PID=$!; PIDS+=("$UPGRADE_PID")
line=""
for _ in $(seq 1 150); do
  line="$(sed -n 's/^ *\(cast send .* --ledger --rpc-url <YOUR_MAINNET_RPC>\)$/\1/p' "$DEVNET/upgrade0.log")"
  [[ -n "$line" ]] && break
  kill -0 "$UPGRADE_PID" 2>/dev/null || break
  sleep 2
done
[[ -n "$line" ]] || { cat "$DEVNET/upgrade0.log"; echo "FAIL: no transaction for the own wallet was printed"; exit 1; }
[[ "$(val_field 0 validator.withdrawal_credentials)" == 0x01* ]] || { echo "FAIL: the switch was offered before 0x01"; exit 1; }
step "chain reads 0x01; send the printed fields from a separate cast (stands in for the wallet)"
line="${line/--ledger/--private-key $WITHDRAWAL_PK}"
line="${line/<YOUR_MAINNET_RPC>/http://127.0.0.1:8545}"
read -r -a send <<< "$line"
timeout 60 "${send[@]}" > "$DEVNET/switch_receipt.txt"
grep -E '^(status|gasUsed)' "$DEVNET/switch_receipt.txt"
rc=0; wait "$UPGRADE_PID" || rc=$?
cat "$DEVNET/upgrade0.log"
[[ "$rc" -eq 0 ]] || { echo "FAIL: upgrade exited $rc"; exit 1; }
step "done: upgrade read 0x02 back"
grep '^Validator 0: credentials 0x02' "$DEVNET/upgrade0.log" >/dev/null
echo "-- rerun on a finished validator --"
upgrade 0 | grep '^Validator 0: credentials 0x02'

echo "=== (b) prysmctl validator withdraw by hand (validator 1) ==="
rm -rf "$HOME/prysm/btec"; mkdir -p "$HOME/prysm/btec"
"$VWC" --generate --force-online --validator-index 1 --key-index 1 --withdrawal-address "$WITHDRAWAL_ADDR" \
  --mnemonic-file "$DEVNET/mnemonic600.txt" --out-dir "$HOME/prysm/btec"
( cd "$HOME/prysm" && ./prysm.sh prysmctl validator withdraw --beacon-node-host=127.0.0.1:3500 --path=./btec --confirm --accept-terms-of-use )
wait_cred 1 0x01

echo "=== (c) on-chain withdrawal credentials ==="
for i in 0 1; do curl -sS "http://127.0.0.1:3500/eth/v1/beacon/states/head/validators/$i" | jq -r '"validator '"$i"': \(.data.validator.withdrawal_credentials)"'; done

echo "=== (d) merge validator 1 into validator 0 ==="
# The mnemonic is new each run: read the pubkeys from the chain by validator index.
pubkey_of() { val_field "$1" validator.pubkey; }
PK0="$(pubkey_of 0)"
PK1="$(pubkey_of 1)"
# A merge is ignored unless the source has been active for SHARD_COMMITTEE_PERIOD (4 epochs here):
# the tool must refuse it before then, and send it after.
merge() { printf '%s\n' "$WITHDRAWAL_PK" | "$VM" --consolidate --beacon-url http://127.0.0.1:3500 --source-pubkey "$PK1" --target-pubkey "$PK0" --yes; }
echo "-- merge before the source is old enough --"
if out=$(merge 2>&1); then
  echo "FAIL: a merge from a too-young source was not refused"; exit 1
fi
grep 'too young to merge' <<< "$out"
wait_for_slot 128
merge
wait_cred 0 0x02
echo "waiting for source validator 1 to exit and transfer balance..."
for _ in $(seq 1 240); do
  bal="$(curl -sS http://127.0.0.1:3500/eth/v1/beacon/states/head/validators/0 | jq -r .data.balance)"
  [ "$bal" -gt 64000000000 ] && break
  sleep 3
done
for i in 0 1; do curl -sS "http://127.0.0.1:3500/eth/v1/beacon/states/head/validators/$i" | jq -r '"validator '"$i"': cred=\(.data.validator.withdrawal_credentials) balance=\(.data.balance) status=\(.data.status)"'; done

echo "=== (e) sign from a saved inventory, as the guide does offline (validator 3) ==="
"$ROOT/install/utils/validator_list.sh" --json > "$DEVNET/inventory.json"
rm -rf "$DEVNET/vwc_inv"
"$VWC" --generate --force-online --validators-json "$DEVNET/inventory.json" --validator-index 3 --key-index 3 \
  --withdrawal-address "$WITHDRAWAL_ADDR" --mnemonic-file "$DEVNET/mnemonic600.txt" --out-dir "$DEVNET/vwc_inv"
"$VWC" --submit --yes --validator-index 3 --withdrawal-address "$WITHDRAWAL_ADDR" --out-dir "$DEVNET/vwc_inv"
wait_cred 3 0x01

echo "=== bad cases ==="
$DEPOSIT --language english generate-mnemonic --mnemonic_language english --output_file "$DEVNET/wrong_mnemonic.txt" >/dev/null
chmod 600 "$DEVNET/wrong_mnemonic.txt"
# A refused case must leave no signed change behind.
nothing_signed() {
  [[ -z "$(find "$1" -name 'bls_to_execution_change*' 2>/dev/null)" ]] || { echo "FAIL: signed files in $1"; exit 1; }
}
must_refuse() { # out-dir key-index address mnemonic-file expected-message
  local out
  if out=$("$VWC" --generate --force-online --validator-index 2 --key-index "$2" --withdrawal-address "$3" \
    --mnemonic-file "$4" --out-dir "$1" 2>&1); then
    echo "FAIL: not refused"; exit 1
  fi
  grep "$5" <<< "$out"
  nothing_signed "$1"
}
echo "-- wrong mnemonic --"
must_refuse "$DEVNET/bad_wrongmnemonic" 2 "$WITHDRAWAL_ADDR" "$DEVNET/wrong_mnemonic.txt" 'mnemonic does not produce'
echo "-- wrong key index --"
must_refuse "$DEVNET/bad_keyindex" 7 "$WITHDRAWAL_ADDR" "$DEVNET/mnemonic600.txt" 'mnemonic does not produce'
echo "-- wrong address checksum --"
must_refuse "$DEVNET/bad_addr" 2 0xf39fd6e51aad88F6F4ce6aB8827279cffFb92266 "$DEVNET/mnemonic600.txt" 'incorrect EIP-55 checksum'
echo "-- already 0x01 (validator 3) --"
out=$("$VWC" --generate --force-online --credential-type all --validator-index 3 --key-index 3 --withdrawal-address "$WITHDRAWAL_ADDR" \
  --mnemonic-file "$DEVNET/mnemonic600.txt" --out-dir "$DEVNET/bad_01" 2>&1) || true
grep 'already 0x01' <<< "$out"
nothing_signed "$DEVNET/bad_01"
echo "-- sign and send validator 2's change --"
"$VWC" --generate --force-online --credential-type all --validator-index 2 --key-index 2 --withdrawal-address "$WITHDRAWAL_ADDR" \
  --mnemonic-file "$DEVNET/mnemonic600.txt" --out-dir "$DEVNET/vwc_v2" >/dev/null
"$VWC" --submit --yes --credential-type all --validator-index 2 --withdrawal-address "$WITHDRAWAL_ADDR" --out-dir "$DEVNET/vwc_v2" 2>&1 | tail -3
echo "-- same change sent again after it is applied --"
wait_cred 2 0x01
if out=$("$VWC" --submit --yes --credential-type all --validator-index 2 --withdrawal-address "$WITHDRAWAL_ADDR" --out-dir "$DEVNET/vwc_v2" 2>&1); then
  echo "FAIL: a change that is already on chain was sent again"; exit 1
fi
grep 'withdrawal_credentials mismatch' <<< "$out"
echo "-- node unreachable (validator 4, a change that is still valid) --"
"$VWC" --generate --force-online --validator-index 4 --key-index 4 --withdrawal-address "$WITHDRAWAL_ADDR" \
  --mnemonic-file "$DEVNET/mnemonic600.txt" --out-dir "$DEVNET/vwc_v4" >/dev/null
if out=$("$VWC" --submit --yes --validator-index 4 --withdrawal-address "$WITHDRAWAL_ADDR" --out-dir "$DEVNET/vwc_v4" --beacon-url http://127.0.0.1:3599 2>&1); then
  echo "FAIL: a submission to an unreachable node was reported as successful"; exit 1
fi
grep 'HTTP 000' <<< "$out"
echo "-- interrupted run --"
rm -rf "$DEVNET/bad_interrupted"
timeout -s INT 0.5 "$VWC" --generate --force-online --validator-index 4 --key-index 4 --withdrawal-address "$WITHDRAWAL_ADDR" \
  --mnemonic-file "$DEVNET/mnemonic600.txt" --out-dir "$DEVNET/bad_interrupted" 2>&1 | tail -3 || true
nothing_signed "$DEVNET/bad_interrupted"
echo "interrupted run left no signed files"
echo "-- consolidation contract with no code --"
PK3="$(pubkey_of 3)"
if out=$(printf '%s\n' "$WITHDRAWAL_PK" | CONSOLIDATION_CONTRACT=0x104Ef4192a97E0A93aBe8893c8A2d2484DFCBAF1 "$VM" --consolidate --dry-run --source-pubkey "$PK3" --target-pubkey "$PK0" 2>&1); then
  echo "FAIL: a contract with no code was accepted"; exit 1
fi
grep -E 'Refusing|invalid consolidation fee' <<< "$out"
echo "-- consolidation signed by a key that does not own the withdrawal address --"
timeout 30 cast send 0xce69695b25098455E8a22574896418d1F23F22B3 --value 1ether --rpc-url http://127.0.0.1:8545 --private-key "$WITHDRAWAL_PK" >/dev/null
PK2="$(pubkey_of 2)"
if out=$(printf '%s\n' "$WRONG_PK" | "$VM" --consolidate --source-pubkey "$PK2" --target-pubkey "$PK2" --yes 2>&1); then
  echo "FAIL: a consolidation signed by the wrong key was not refused"; exit 1
fi
grep 'That key is for' <<< "$out"
sleep 10
curl -sS http://127.0.0.1:3500/eth/v1/beacon/states/head/validators/2 | jq -r '"validator 2 after wrong-key consolidation: cred=\(.data.validator.withdrawal_credentials) status=\(.data.status)"'
echo "=== (f) guided path with a pasted key (validator 5), and hardware wallets with no device ==="
sign_change 5
T0=$SECONDS
step "one run: submit, wait for 0x01, confirm, paste the key, wait for 0x02"
rc=0; out=$(printf 'yes\n%s\n' "$WITHDRAWAL_PK" |
  upgrade 5 --withdrawal-address "$WITHDRAWAL_ADDR" --changes-dir "$DEVNET/changes-5" --yes 2>&1) || rc=$?
echo "$out"
[[ "$rc" -eq 0 ]] || { echo "FAIL: upgrade exited $rc"; exit 1; }
step "done"
grep '^Validator 5: credentials 0x02' <<< "$out" >/dev/null
for device in ledger trezor; do
  rc=0; out=$(printf 'yes\n' | upgrade 3 "--$device" 2>&1) || rc=$?
  [[ "$rc" -eq 1 ]] || { echo "$out"; echo "FAIL: --$device with no device exited $rc"; exit 1; }
  grep -E "Could not connect to|Could not read the $device" <<< "$out"
done

echo "=== final assertions ==="
state() { curl -sS "http://127.0.0.1:3500/eth/v1/beacon/states/head/validators/$1"; }
[[ "$(state 0 | jq -r .data.validator.withdrawal_credentials)" == 0x02* ]]
[[ "$(state 0 | jq -r .data.balance)" -gt 64000000000 ]]
[[ "$(state 1 | jq -r .data.status)" == withdrawal_* ]]
[[ "$(state 2 | jq -r .data.validator.withdrawal_credentials)" == 0x01* ]]
[[ "$(state 3 | jq -r .data.validator.withdrawal_credentials)" == 0x01* ]]
[[ "$(state 5 | jq -r .data.validator.withdrawal_credentials)" == 0x02* ]]
echo "PASS: guided 0x00 -> 0x01 -> 0x02, merge, and wrong-key refusal (EL=$EL)"
echo "=== done ==="
