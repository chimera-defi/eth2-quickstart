# Validator Management

Several standalone helper scripts for managing validators on this node.
They are also available through the unified `eth2qs.sh` wrapper.

---

## Moving from 0x00 to 0x01 (and optionally 0x02)

**0. Before you start.** You need the validators' 24-word withdrawal mnemonic
(offline computer only), a withdrawal address whose wallet you control, and a
synced, up-to-date node. Cannot be undone: the `0x01` withdrawal address is
permanent, and `0x02` cannot return to `0x01` without exit and redeposit.

**1. Read current credentials (audit).** On the node:

```bash
./scripts/eth2qs.sh credentials audit
```

See each validator's prefix (`0x00` / `0x01` / `0x02`), balance, status, queue
state. Only `0x00` validators need steps 3-5. Save the inventory to carry
offline: `./install/utils/validator_list.sh --json > withdrawal-inventory.json`.

**2. Check the withdrawal address.**

```bash
./scripts/eth2qs.sh credentials check-address --address 0x<addr> --el-rpc http://127.0.0.1:8545
```

See `Type: EOA` / `EIP-7702 delegated EOA` / `contract wallet` and the
pubkey-exposure advice it prints.

**3. Sign offline, one validator first.** The signing computer is a Linux
x86-64 machine with `python3` and `ip` (package `iproute2`) and no network (a
live USB works). Without `ip` the helper cannot tell it is offline and refuses
to sign.

On any online computer, download ethstaker-deposit-cli **1.4.0** and check it:

```bash
curl -fsSL -o deposit.tar.gz https://github.com/ethstaker/ethstaker-deposit-cli/releases/download/v1.4.0/ethstaker_deposit-cli-f5bb1fa-linux-amd64.tar.gz
echo "f4cf3a7144df4483530ac6f9d0748d6f606b1855cf0e4c0fe5272e94c2911d95  deposit.tar.gz" | sha256sum -c -
```

Copy `deposit.tar.gz` and your node's checkout of this repo (with
`withdrawal-inventory.json` from step 1 in it) to a USB stick. On the offline
computer, in the folder holding `deposit.tar.gz`:

```bash
echo "f4cf3a7144df4483530ac6f9d0748d6f606b1855cf0e4c0fe5272e94c2911d95  deposit.tar.gz" | sha256sum -c -
tar xzf deposit.tar.gz
mkdir -p ~/.local/bin
cp ethstaker_deposit-cli-f5bb1fa-linux-amd64/deposit ~/.local/bin/
export PATH="$HOME/.local/bin:$PATH"
deposit --version        # must report version 1.4.0
```

Then, still offline, from the repo folder:

```bash
./install/utils/validator_withdrawal_changes.sh --generate \
  --validators-json withdrawal-inventory.json \
  --validator-index <INDEX> --key-index <N> \
  --withdrawal-address 0x<MixedCaseChecksum> --out-dir /path/to/usb/changes
```

- Do **not** pass `--force-online`: the helper refuses to sign on any machine
  with a default route; offline it proceeds without the flag. The devnet proof
  used `--force-online` only because its test machine was online.
- The mnemonic goes to a hidden prompt or `--mnemonic-file` (mode 600, no
  symlink) and never touches the node, the server, or any agent.
- `--key-index` is the mnemonic key number of the first validator (default 0);
  wrong number or mnemonic signs nothing (`Nothing was signed.`).
- Paste the withdrawal address mixed-case exactly as your wallet shows it;
  all-one-case, wrong checksum, zero address: refused.
- Carry back the folder the last line of `--generate` names, whole, with
  `cp -r`: it holds `bls_to_execution_change-<time>.json` and the hidden
  `.eth2qs-withdrawal-manifest`; `cp folder/*` skips hidden files and
  `--submit` refuses without the manifest.

**4. Submit from the node.**

```bash
./install/utils/validator_withdrawal_changes.sh --submit --yes \
  --out-dir /path/to/changes --validator-index <INDEX> --withdrawal-address 0x<same case>
```

Pass the same `--validator-index` and `--withdrawal-address` (same upper and
lower case) as when signing. Submission first checks `/eth/v1/node/syncing` and
refuses while `is_syncing: true`. See `Accepted ... into the pool (not yet
applied on chain)` — the node took the message; the chain has not applied it.

**5. Confirm `0x01`, then do the rest.** `./scripts/eth2qs.sh credentials
audit` again: the prefix reads `0x01`. Repeat steps 3-4 for the remaining
`0x00` validators (`--validator-index i1,i2,...`, same list to `--submit`),
confirming each batch the same way. `--key-index` is then the key number of the
lowest-index validator in the list, and the others must follow it (n+1, n+2,
...) in validator-index order: if your key numbers run in index order, the batch
after key `N` starts at `N+1`. A wrong number signs nothing.

**6. Optional `0x02`: self-consolidation.** To let this repo send the
transaction (the temporary-keystore flow here and in step 7), the node needs
Foundry `cast`: use the pinned, checksum-verified install at the end of
**Manual execution** under
[Consolidation](#2-consolidation-eip-7251). Preview with

```bash
./scripts/eth2qs.sh credentials consolidate-prepare \
  --el-rpc http://127.0.0.1:8545 \
  --source-pubkey <PK> --target-pubkey <same PK>
```

and send the printed `From` / `To` / `Value` / `Data` from the withdrawal
address's own wallet (hardware or browser). Or the temporary-keystore flow:
`credentials consolidate-submit --el-rpc http://127.0.0.1:8545 --source-pubkey
<PK> --target-pubkey <PK> --yes` reads the private key from a hidden stdin
prompt into a temporary keystore and refuses a key that is not the withdrawal
address (`That key is for X, but the source validator withdraws to Y. ...
Nothing was sent.`). Success means the transaction succeeded **and** later
`credentials audit` reads `0x02` — the chain can ignore a request even after a
successful transaction (`Transaction <hash> succeeded. The beacon chain applies
the switch later: check that the credentials read 0x02.`).

**7. Merging validators.** `credentials consolidate-submit --source-pubkey
<SOURCE> --target-pubkey <TARGET>` (`--yes` skips only the confirmation). The
tool enforces before anything is sent: both `active_ongoing`; source already
`0x01` or `0x02`; target already `0x02` (step 6 first); for a merge the source
old enough (`activation_epoch` + `SHARD_COMMITTEE_PERIOD`, mainnet 256 epochs,
about 27 hours — `The source validator is too young to merge: ... Nothing was
sent.`) and no pending partial withdrawal (`still has a pending partial
withdrawal. ... Nothing was sent.`). The sender must be the source validator's
withdrawal address; its key signs, and a merge exits the source automatically
(`Consolidation permanently exits the source validator.`). The tool can only
report the transaction, so check afterwards that the source validator shows an
exit (`credentials audit`).

**If something goes wrong** (real script messages):

- `Refusing to generate signed BLS-to-execution messages on a networked machine.` — sign offline; `--force-online` is test/CI only.
- `This helper needs ethstaker-deposit-cli 1.4.0; it answers that release's prompts one by one.` / `Deposit CLI not found: put ethstaker-deposit-cli 1.4.0 ('deposit') on PATH.`
- `<file> is accessible by group/others (mode <mode>); chmod 600 <path> first` / `Refusing to read <label> from a symlink: <path>`
- `<addr> has an incorrect EIP-55 checksum. Re-verify the address from an independent source before proceeding.` / `has no EIP-55 checksum (all one letter case). Paste the mixed-case address exactly as your wallet shows it.` / `is the zero address. Funds sent there are lost.`
- `Nothing was signed.` — wrong mnemonic (`The mnemonic does not produce these validators' withdrawal credentials`), or wrong `--key-index`.- `Validator <idx> is already 0x01 (withdrawal address <addr>); skipping.`
- `Missing generation manifest in <dir>. Run --generate first and submit from the generated staging directory.` — `copying folder/* leaves it behind.`
- `Beacon node reports is_syncing=true ... Refusing to submit while the node is still syncing.`
- `Rejected validator <a>: <b>` per index; retry the same files after fixing rejected entries; `Submission summary: <n> accepted into the pool (not yet applied on chain), <m> rejected.`
- `cast send failed. Check the sender's recent transactions before sending again.` / `Transaction <hash> reverted, so no request was made. Only the gas was spent.` / `Sent <hash>, but could not read its receipt. Check that transaction before sending again.`
- Wrong key: `That key is for X, but the source validator withdraws to Y. The chain would ignore the request and keep the fee. Nothing was sent.`
- `Could not query the consolidation fee from the execution layer. Refusing to submit an underpaid consolidation transaction.` / `CONSOLIDATION_CHAIN is '<X>', but the execution layer is mainnet (chainId 1). Nothing was sent.`

---

## Quick Reference

```bash
# List local validators (human-readable table)
./scripts/eth2qs.sh validators
./install/utils/validator_list.sh

# List local validators (JSON — for scripting)
./scripts/eth2qs.sh validators --json
./install/utils/validator_list.sh --json

# Go straight to voluntary exit flow
./scripts/eth2qs.sh validator-exit
./install/utils/validator_exit.sh

# Go straight to 0x02 validator creation flow
./scripts/eth2qs.sh validator-create-0x02
./install/utils/validator_create_0x02.sh

# Preview / generate / submit BLS-to-execution changes for 0x00 validators
./scripts/eth2qs.sh validator-withdrawal-changes --dry-run --generate --submit --yes
./scripts/eth2qs.sh validator-withdrawal-changes --generate --submit --yes
./install/utils/validator_withdrawal_changes.sh --dry-run --generate --submit --yes

# Interactive management menu (exit / consolidate)
./scripts/eth2qs.sh validator-manage
./install/utils/validator_manage.sh

# Preview an EIP-7251 consolidation without importing keys or sending a TX
./scripts/eth2qs.sh credentials consolidate-prepare --el-rpc http://127.0.0.1:8545 \
  --source-pubkey <SOURCE_PUBKEY> --target-pubkey <TARGET_PUBKEY>

# Go straight to consolidation flow (EIP-7251)
./scripts/eth2qs.sh validator-manage --consolidate
./install/utils/validator_manage.sh --consolidate

# Submit a consolidation (use consolidate-prepare first; `--yes` skips only the confirmation, the key is still read from stdin)
./scripts/eth2qs.sh credentials consolidate-submit --el-rpc http://127.0.0.1:8545 \
  --source-pubkey <SOURCE_PUBKEY> --target-pubkey <TARGET_PUBKEY> --yes
```

---

## `validator_list.sh` — How It Works

1. Detects the running consensus client from the `validator` systemd service.
2. Scans the client's well-known keystore directory for EIP-2335 keystore files.
3. Extracts the public key from each keystore's JSON.
4. Queries the local beacon node API (`/eth/v1/beacon/states/head/validators`)
   filtered to those public keys only.
5. Displays a table with validator index, pubkey, status, balance, withdrawal credential type, and effective balance.
6. For Prysm, also checks `~/.eth2validators/prysm-wallet-v2/direct/accounts/` and falls back to `prysm.sh validator accounts list` if direct file parsing yields nothing.
7. Emits inventory freshness metadata in the JSON output (`generated_at_utc`, `beacon_query_status`) so operators can tell when the snapshot was taken and whether the beacon query succeeded.

**Nothing is read from the network validator set** — only validators whose
keystore files exist on this machine are shown.

### Keystore Directories by Client

| Client     | Keystore directory                                      |
|------------|---------------------------------------------------------|
| Lighthouse | `~/.lighthouse/mainnet/validators/`                     |
| Prysm      | `~/prysm/` and `~/.eth2validators/prysm-wallet-v2/direct/accounts/` |
| Teku       | `~/.local/share/teku/validator/keys/`                   |
| Lodestar   | `~/.local/share/lodestar/validator/keystores/`          |
| Nimbus     | `~/.local/share/nimbus/validators/`                     |
| Grandine   | `~/.local/share/grandine/validator/keystores/`          |

### JSON Output Schema

```json
{
  "client": "lighthouse",
  "beacon_url": "http://127.0.0.1:5052",
  "generated_at_utc": "2026-06-04T00:00:00Z",
  "beacon_query_status": "ok",
  "validators": [
    {
      "index": "123456",
      "balance": "32004100000",
      "status": "active_ongoing",
      "validator": {
        "pubkey": "0xabc...",
        "effective_balance": "32000000000",
        ...
      }
    }
  ]
}
```

---

## `validator_exit.sh` — Focused Exit Flow

This helper wraps the existing exit path, but it starts with a targeted checklist
for legacy validators.

1. Shows the current local validator inventory via `validator_list.sh`.
2. Reminds you that `0x00` validators need credential upgrades before any
   withdrawals can be swept.
3. Hands off to `validator_manage.sh --exit` for the interactive client-specific
   exit flow.

## `validator_create_0x01.sh` — Standard Entry Flow

This helper is the matching entry path for standard non-compounding validators.

1. Prints the offline key-generation checklist.
2. Shows the current local validator inventory so you can compare against the
   node you are about to import into.
3. Launches the local deposit CLI if available, or prints the exact command
   template with standard / `0x01` withdrawal credentials. It passes the CLI's
   regular-withdrawal flag, because ethstaker-deposit-cli 1.4.0 otherwise
   creates `0x02` validators by default.

## `validator_create_0x02.sh` — Compounding Entry Flow

This helper is the matching entry path for modern validators.

1. Prints the offline key-generation checklist.
2. Shows the current local validator inventory so you can compare against the
   node you are about to import into.
3. Launches the local deposit CLI if available, or prints the exact command
   template when you are running the tool manually.
4. Reminds you to select compounding / `0x02` withdrawal credentials during the
   deposit CLI prompts.

## `validator_withdrawal_changes.sh` — BLS-to-Execution Change Flow

This helper generates and optionally submits signed BLS-to-execution change
messages for validators that still use `0x00` withdrawal credentials. It is the
first step before a later voluntary exit if you want the validator to become
withdrawable.

1. Shows the current local validator inventory, including withdrawal credential
   type and inventory freshness metadata.
2. Filters the inventory to the selected credential type (default `0x00`).
   Validators already on `0x01` are reported with their withdrawal address and
   skipped before the deposit CLI is invoked.
3. Supports `--dry-run` so operators can preview the exact signing and submit
   commands without writing or POSTing anything.
4. Uses [ethstaker-deposit-cli](https://github.com/ethstaker/ethstaker-deposit-cli/releases)
   **1.4.0** (`deposit` on `PATH`) to generate signed BLS-to-execution change
   JSON files from a withdrawal mnemonic and execution address. Any other
   version stops before the mnemonic is asked for, because the helper answers
   that release's prompts one by one.
5. Writes a staging manifest alongside the generated JSON and only submits if
   the manifest matches the current selector, chain, validator indices,
   withdrawal credentials, address, and the file set in the folder.
6. Optionally POSTs the generated JSON files to the local beacon node REST API
   at `/eth/v1/beacon/pool/bls_to_execution_changes`.
7. Works with the repo's Prysm + geth stack as long as the beacon REST API is
   reachable from the node running the helper.

### Signing

```bash
./install/utils/validator_withdrawal_changes.sh --generate \
  --withdrawal-address <addr> --validator-index <index> --key-index <key number> \
  --validators-json <validator list captured on the node>
```

- Sign on a machine with no network. The helper refuses otherwise.
- Paste the withdrawal address with its mixed upper and lower case, exactly as
  your wallet shows it. That case is the address's checksum; an address in one
  case, and the zero address, sign nothing.
- The mnemonic is read from a hidden prompt (or `--mnemonic-file`, mode 600) and
  typed into the CLI's own prompt. It is never put on a command line, and the
  CLI's output is not shown, because the CLI can print the words back.
- `--key-index` is the mnemonic key number of the first selected validator
  (default 0); the rest take the following numbers in ascending validator index
  order. A wrong number or mnemonic is refused by the CLI and nothing is signed.
- `--validator-index` limits a run to the listed validators, so one can be
  changed first. Pass the same value to `--submit`.
- BIP-39 passphrases are not supported.

### Submitting from the node

Signing leaves two files in the output folder: `bls_to_execution_change-<time>.json`
and a **hidden** one, `.eth2qs-withdrawal-manifest`. Both have to reach the node.
The folder is `validator_withdrawal_changes/`, or a `run-*` folder inside it when
it already held JSON; the last line of `--generate` names it.

```bash
# on the signing machine: copy the folder, not folder/*, which skips hidden files
cp -r <folder named by --generate> /media/usb/changes

# on the node
./install/utils/validator_withdrawal_changes.sh --submit --out-dir /path/to/changes \
  --validator-index <index> --withdrawal-address <addr>
```

- Pass the same `--validator-index`, `--credential-type`, `--chain` and
  `--withdrawal-address` (same upper and lower case) as when signing.
- Submission first checks `/eth/v1/node/syncing` and refuses to submit while the
  node reports `is_syncing: true`.
- Nothing is sent unless the manifest matches that selection and the listed JSON
  files are exactly those in the folder. A batch response with HTTP 400 and a
  per-index failure list reports how many changes the node accepted and each
  rejected validator's reason; retrying the same files after fixing the rejected
  entries is allowed.
- `Accepted` means the node took the message into its pool, not that the chain
  applied it. Check later with `validator_list.sh` that the credentials start
  with `0x01`.
- The next `--generate` deletes `run-*` folders older than 7 days.

## `validator_manage.sh` — Operations

### 1. Voluntary Exit

> **This is permanent and irreversible.** An exited validator cannot
> re-enter the active set.

The exit flow:

1. Shows all local validators (same discovery as `validator_list.sh`).
2. Prompts for the validator index or pubkey to exit. Enter `all` to exit
   all local validators.
3. Requires you to type `yes` to confirm.
4. Calls the client-specific exit CLI.

**Per-client exit commands** (called internally, shown here for reference):

| Client     | CLI (flags as called internally; `<csv>` is the comma-separated pubkey list) |
|------------|------------------------------------------------------------------------|
| Lighthouse | `lighthouse account validator exit --beacon-node <url> --no-confirmation --password-file ~/secrets/pass.txt --pubkeys <csv>` |
| Prysm      | `prysm.sh validator accounts voluntary-exit --wallet-dir=<dir> --wallet-password-file ~/secrets/pass.txt --beacon-rpc-provider=<url> --accept-terms-of-use --public-keys=<csv>` (uses `PRYSM_BEACON_RPC_PROVIDER` when set, otherwise derives a local RPC provider) |
| Teku       | `teku voluntary-exit --beacon-node-api-endpoint=<url> --validator-public-key=<csv> --validator-keys=<keys>:<passwords>` |
| Lodestar   | `lodestar validator voluntary-exit --beaconNodes=<url> --dataDir=<dir> --pubkeys=<csv>` |
| Nimbus     | `nimbus_beacon_node deposits exit --data-dir=~/.local/share/nimbus --rest-url=<url> --validator=<pk>` (one call per pubkey) |
| Grandine   | Uses `ethdo` (see below)                                               |

**Universal alternative — ethdo:**

```bash
# Install (pinned release binary, checksum-verified — not `go install ...@latest`)
tag=v1.39.1
base="https://github.com/wealdtech/ethdo/releases/download/$tag"
curl -fsSL -o ethdo.tar.gz "$base/ethdo-1.39.1-linux-amd64.tar.gz"
curl -fsSL -o ethdo.tar.gz.sha256 "$base/ethdo-1.39.1-linux-amd64.tar.gz.sha256"
test "$(cat ethdo.tar.gz.sha256)" = "$(sha256sum ethdo.tar.gz | cut -d' ' -f1)" \
  || { echo "ethdo checksum mismatch"; exit 1; }
mkdir -p ~/.local/bin && tar -xzf ethdo.tar.gz -C ~/.local/bin && rm ethdo.tar.gz ethdo.tar.gz.sha256
# arm64: replace linux-amd64 with linux-arm64 in both URLs

# Exit a specific validator
ethdo validator exit \
  --validator=<index_or_pubkey> \
  --connection=http://127.0.0.1:5052
```

### 2. Consolidation (EIP-7251)

Consolidation merges two of your validators into one, combining their
balances (or upgrades one validator's credentials). The source validator exits;
its stake moves to the target.

#### Eligibility rules

The helper enforces these rules against the local validator inventory **before**
querying the fee or sending any transaction, because the consensus layer
silently drops invalid requests and the fee would be lost:

| Case | Source (`--source-pubkey`) | Target (`--target-pubkey`) | Result |
|------|----------------------------|----------------------------|--------|
| **Self-consolidation** (`source == target`) | `active_ongoing`, `0x01` | same validator (`0x01`) | Upgrades `0x01` → `0x02` compounding credentials |
| **Merge** (`source != target`) | `active_ongoing`, `0x01` or `0x02` | `active_ongoing`, must be `0x02` | Source exits; stake moves into the `0x02` target |

- `0x00` validators are never eligible for consolidation; perform a
  BLS-to-execution change (`validator-withdrawal-changes` / `credentials
  change-prepare`) to `0x01` and, for a merge target, self-consolidate to
  `0x02` first.
- The source validator's withdrawal address must be one you control; its
  private key signs the transaction.
- Both validators must be `active_ongoing` (not `active_exiting`, `pending_*`,
  `exited_*`, etc.).
- The source of a merge must have been active for 256 epochs (about 27 hours)
  and have no partial withdrawal still pending. The chain ignores a merge that
  breaks either rule; the helper reads both from the beacon node and stops.
- A dynamic fee is required (queried live from the contract).
- `CONSOLIDATION_CHAIN` (default `mainnet`) must match the node: `mainnet` means
  `chainId` 1. On another network set it and `CONSOLIDATION_CONTRACT`.

**Contract:** `0x0000BBdDc7CE488642fb579F8B00f3a590007251` (mainnet)

The consolidation flow:

1. Shows all local validators.
2. Prompts for source pubkey and target pubkey, then validates both against the
   local inventory — enforcing the table above (0x01 for self-consolidation,
   0x01/0x02 source for a merge, 0x02 target, and `active_ongoing` status; for
   a merge also the source's age and pending partial withdrawals) — before any
   transaction is sent.
3. Queries the current fee from the consolidation contract.
4. Shows the calldata, the `cast send` command and the **sender**: the source
   validator's withdrawal address. The chain ignores a request from any other
   address and keeps the fee.
5. Imports the withdrawal key into a temporary keystore, checks that it is the
   key for that sender, and only then sends (requires
   [Foundry](https://getfoundry.sh) `cast`).

##### Previewing the transaction fields for your own wallet

`credentials consolidate-prepare ...` (and
`install/utils/validator_manage.sh --consolidate --dry-run`) also prints the
EIP-7251 transaction fields:

- `From`: the source validator's withdrawal address (the only address that can send the TX)
- `To`: the consolidation contract
- `Value`: the current consolidation fee (in wei and ETH)
- `Data`: the calldata (the source and target validator pubkeys)

These are the fields to send from your own wallet, e.g. a hardware or browser
wallet: when you will sign in your own wallet, do not paste a private key.
The fee changes block by block; a value too low for the current fee reverts
the transaction.

`./scripts/eth2qs.sh credentials consolidate-prepare ...` runs the checks and preparation steps (it does not import keys) as a
dry-run preview; `credentials consolidate-submit ... --yes` runs the full flow.
The same flags work with `install/utils/validator_manage.sh --consolidate
[--dry-run]`.

**Manual execution** (if you prefer to avoid the interactive prompt):

```bash
# Import the withdrawal key into a temporary keystore, then send with cast.
cast wallet import --interactive --keystore-dir <TEMP_DIR> <ACCOUNT_NAME>
cast send 0x0000BBdDc7CE488642fb579F8B00f3a590007251 \
  --value <fee_wei>wei \
  --data 0x<source_pubkey_hex><target_pubkey_hex> \
  --rpc-url http://127.0.0.1:8545 \
  --keystore <TEMP_KEYSTORE> \
  --password-file <TEMP_PASSWORD_FILE>

# The temporary keystore holds the withdrawal key; its password file must be
# private (chmod 600 <TEMP_PASSWORD_FILE>) and both go away afterwards:
rm -rf <TEMP_DIR> <TEMP_PASSWORD_FILE>

# Install Foundry if needed (pinned release, checksum-verified against the
# release's own .sha256 asset — never pipe curl to bash):
tag=v1.11.0
base="https://github.com/foundry-rs/foundry/releases/download/$tag"
curl -fsSL -o foundry_v1.11.0_linux_amd64.tar.gz "$base/foundry_v1.11.0_linux_amd64.tar.gz"
curl -fsSL -o foundry_v1.11.0_linux_amd64.tar.gz.sha256 "$base/foundry_v1.11.0_linux_amd64.sha256"
sha256sum -c foundry_v1.11.0_linux_amd64.tar.gz.sha256 || { echo "foundry checksum mismatch"; exit 1; }
mkdir -p ~/.local/bin && tar -xzf foundry_v1.11.0_linux_amd64.tar.gz -C ~/.local/bin
rm foundry_v1.11.0_linux_amd64.tar.gz foundry_v1.11.0_linux_amd64.tar.gz.sha256
# arm64: replace linux_amd64 with linux_arm64 in both URLs
```

#### Worked example (from `eth2qs_rehearsal.txt`)

The devnet rehearsal (`test/rehearsal/run_rehearsal.sh`, mock beacon/EL)
starts with three local validators — `100` (`0xabc1…0001`), `101`
(`0xabc2…0002`), and `102` (`0xabc3…0003`) — all `active_ongoing` with `0x01`
credentials after their BLS-to-execution changes:

1. **Self-consolidation: upgrade validator `100` from `0x01` to `0x02`.**
   Use the same pubkey as source and target:

   ```bash
   ./scripts/eth2qs.sh credentials consolidate-prepare \
     --el-rpc http://127.0.0.1:19001 \
     --source-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001 \
     --target-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001
   ./scripts/eth2qs.sh credentials consolidate-submit \
     --el-rpc http://127.0.0.1:19001 \
     --source-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001 \
     --target-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001 \
     --yes
   ```

   The helper logs `Self-consolidation: upgrading <pubkey> (0x01 -> 0x02
   credentials)`, builds calldata with the same pubkey twice, and after the
   `cast send` succeeds the audit shows validator `100` with prefix `0x02`.

2. **Merge: move validator `101` into the now-`0x02` target `100`.**

   ```bash
   ./scripts/eth2qs.sh credentials consolidate-submit \
     --el-rpc http://127.0.0.1:19001 \
     --source-pubkey 0xabc200000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002 \
     --target-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001 \
     --yes
   ```

   Calldata is `0x<source 101><target 100>`; the mock chain records
   `consolidation 0xabc2… -> 0xabc1…`. The final `credentials audit` shows
   `100` as `0x02 active_ongoing`, `101` as `0x01 active_exiting` (source
   exits automatically), and `102` untouched as `0x01 active_ongoing`.
   Attempting the merge before the self-upgrade would be rejected locally
   because target `100` was still `0x01`.

---

## Beacon API Ports by Client

The scripts auto-detect the correct port from the `cl` systemd service.

| Client     | Default Port |
|------------|--------------|
| Lighthouse | 5052         |
| Prysm      | 3500         |
| Teku       | 5051         |
| Lodestar   | 9596         |
| Nimbus     | 5052         |
| Grandine   | 5052         |

---

## Troubleshooting

**"No keystore files found"**
- Check that validator keys have been imported into the client's keystore
  directory (see table above).
- Run `systemctl status validator` to confirm the service is running.

**"No validator data returned from beacon node"**
- The beacon node may still be syncing. Check with `./scripts/eth2qs.sh doctor`.
- Verify the beacon node is reachable: `curl -s http://127.0.0.1:5052/eth/v1/node/syncing`

**Withdrawal change generation fails**
- The helper needs ethstaker-deposit-cli 1.4.0, the withdrawal mnemonic (no BIP-39 passphrase) and a valid execution address.
- "does not produce these validators' withdrawal credentials": wrong mnemonic, or wrong `--key-index`.
- "asked a yes/no question": choose an `--out-dir` only you can write to, with no symlink in the path.
- If you are using Prysm, make sure the beacon REST API is reachable from the node running the helper, and set `PRYSM_BEACON_RPC_PROVIDER` if your beacon RPC port is not the default `127.0.0.1:4000`.
- Use `--validators-json` with a fixture if you want to rehearse the flow without touching live keys.

**Exit command fails with unknown flag**
- Client versions change CLI flags. If the auto-detected command fails,
  use the manual `ethdo` path shown in the output.
