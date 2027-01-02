# Validator Management

Several standalone helper scripts for managing validators on this node.
They are also available through the unified `eth2qs.sh` wrapper.

---

## Moving from 0x00 to 0x01 (and optionally 0x02)

An existing validator cannot go from `0x00` to `0x02` in one step. It takes two
signatures: a credential change signed with your 24 words (`0x00` → `0x01`, steps
3-5), then, if you want compounding, a transaction from the withdrawal address
(`0x01` → `0x02`, step 6). See [0x01 or 0x02](#0x01-or-0x02) before step 6.

**One command for both.** On the node:

```bash
./scripts/eth2qs.sh credentials upgrade --validator-index <INDEX> \
  --withdrawal-address 0x<MixedCaseChecksum>
```

Each run reads the chain and does only the next step. Once the switch
transaction was sent, rerun with `--own-wallet`, which only waits; `--ledger`,
`--trezor` and `--paste-key` would send it again and cost the fee and gas twice.

- `0x00`: prints the offline signing command (step 3). Rerun with
  `--changes-dir /path/to/changes` to submit it and wait for `0x01`.
- `0x01`: offers the switch to `0x02` (step 6) and waits until the chain reads
  `0x02`. Add `--to 0x01` to stop before this.
- Exit code 3 means it is waiting on you or on the chain.

Steps 1-7 are the same path by hand.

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

**6. Optional `0x02`: switch with a hardware wallet.** The switch is a
"consolidation" of the validator into itself, sent from the withdrawal address.
It cannot be undone. Do one validator first and wait for it to read `0x02`.
Any balance above 32 ETH is staked again at the switch, not paid out; to have it
paid out, wait for the sweep to pay it before switching.

*Your wallet is on your own computer and the node is a remote server* (hardware
or browser wallet):

```bash
./scripts/eth2qs.sh credentials upgrade --validator-index <INDEX> --own-wallet
```

It sends nothing and asks for no key. It waits for `0x02` while you:

1. Type `https://launchpad.ethereum.org/en/validator-actions` into your browser
   and connect the wallet that holds the withdrawal address (a hardware wallet
   connects through its browser wallet).
2. Select the validator. Check its index and public key.
3. In the row **Upgrade account to compounding**, press **Upgrade account**, read
   the warning, press **Upgrade account** again, and confirm in the wallet.
4. On the device screen the recipient must be
   `0x0000BBdDc7CE488642fb579F8B00f3a590007251`. Reject anything else.

The same command also prints the `From` / `To` / `Value` / `Data` fields and a
`cast send` line, if you would rather send the transaction yourself.

*The device is plugged into the computer running the command.* Install Foundry
`cast` with the pinned, checksum-verified install at the end of **Manual
execution** under [Consolidation](#2-consolidation-eip-7251), unlock the device,
open its Ethereum app, then:

```bash
./scripts/eth2qs.sh credentials upgrade --validator-index <INDEX> --ledger   # or --trezor
```

To keep the device on your own computer while the node is remote, run the same
command from a copy of this repo there (Linux; on a Mac use the browser route
above), through an SSH tunnel (no validator keys are needed on it). The beacon port is 5052 on Lighthouse, Nimbus and Grandine,
3500 on Prysm, 5051 on Teku, 9596 on Lodestar:

```bash
ssh -N -L 5052:127.0.0.1:5052 -L 8545:127.0.0.1:8545 user@your-server   # leave running
./scripts/eth2qs.sh credentials upgrade --validator-index <INDEX> --ledger \
  --beacon-url http://127.0.0.1:5052 --el-rpc http://127.0.0.1:8545
```

It finds the withdrawal address among the first ten accounts (otherwise give
`--hd-path`), tells you what to check on the screen, and sends. If a Ledger
rejects the data, turn on blind signing in its Ethereum app. The Ledger and
Trezor paths are tested with a stand-in for `cast`, not with a device.

*Pasting the private key* (`--paste-key`) imports it into a temporary keystore on
this machine. It is the least safe choice.

The same flags work on `credentials consolidate-submit --source-pubkey <PK>
--target-pubkey <same PK>`. Success means `credentials audit` reads `0x02`: the
chain can ignore a request even when its transaction succeeds.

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

### 0x01 or 0x02

| | `0x01` | `0x02` (compounding) | Source |
|---|---|---|---|
| Rewards above 32 ETH | Paid to the withdrawal address automatically, every few days, no gas | Stay staked and earn, up to 2048 ETH; only the part above 2048 is paid automatically. The counted balance grows in 1 ETH steps, each reached 0.25 ETH late (33.25 counts as 33) | [ethereum.org][maxeb] |
| Balance already above 32 ETH when you switch | — | Staked again through the deposit queue; not paid out | [Launchpad source][lp-up], [consensus specs][specs] |
| Taking some ETH out | Only the automatic payout | A request from the withdrawal address: a fee (1 wei minimum, rising with demand; overpayment is not refunded) plus gas. At least 32 ETH stays. It waits in the exit queue, then about 27 hours, then the next payout | [EIP-7002][7002], [consensus specs][specs] |
| Leaving entirely | Voluntary exit (validator key), or a request from the withdrawal address | Same | [EIP-7002][7002], [Launchpad][lp-wd] |
| Cannot be undone | The withdrawal address | No way back to `0x01` short of exiting and depositing again | [ethereum.org][maxeb] |
| Merging | Can be merged into a `0x02` validator (it then exits) | Can be merged away, and is the only kind that can receive | [EIP-7251][7251] |
| Glamsterdam | These rules do not change. Exit capacity rises about 4x and merge capacity about 2x, so queues shorten | Same | [ethereum.org][glam], [EIP-7773][7773] |

Pick `0x01` if you want rewards to arrive in your wallet by themselves. Pick
`0x02` to compound them or to merge validators. You can switch from `0x01` at any
later time. On 2 January 2027 [validatorqueue.com](https://www.validatorqueue.com)
showed about 5 days for a full payout sweep and 20 days for the exit queue, so
taking ETH out of a `0x02` validator was the slower of the two. A draft for a
later upgrade ([EIP-8483](https://eips.ethereum.org/EIPS/eip-8483)) accepts
post-quantum key registration from `0x01` as well as `0x02`.

[maxeb]: https://ethereum.org/roadmap/pectra/maxeb/
[lp-up]: https://github.com/ethereum/staking-launchpad/blob/dev/src/pages/Actions/components/UpgradeCompounding.tsx
[specs]: https://github.com/ethereum/consensus-specs/blob/master/specs/electra/beacon-chain.md
[7002]: https://eips.ethereum.org/EIPS/eip-7002
[lp-wd]: https://launchpad.ethereum.org/en/withdrawals
[7251]: https://eips.ethereum.org/EIPS/eip-7251
[glam]: https://ethereum.org/roadmap/glamsterdam/
[7773]: https://eips.ethereum.org/EIPS/eip-7773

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

# 0x00 to 0x01: sign on an offline computer, submit from the node.
# Commands: "Moving from 0x00 to 0x01" above, steps 3 and 4. All options:
./scripts/eth2qs.sh validator-withdrawal-changes --help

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
  --source-pubkey <SOURCE_PUBKEY> --target-pubkey <TARGET_PUBKEY> --yes --paste-key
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
- Verify the beacon node is reachable: `curl -s http://127.0.0.1:3500/eth/v1/node/syncing` (Prysm; other clients use the port in the table above)

**Withdrawal change generation fails**
- The helper needs ethstaker-deposit-cli 1.4.0, the withdrawal mnemonic (no BIP-39 passphrase) and a valid execution address.
- "does not produce these validators' withdrawal credentials": wrong mnemonic, or wrong `--key-index`.
- "asked a yes/no question": choose an `--out-dir` only you can write to, with no symlink in the path.
- If you are using Prysm, make sure the beacon REST API is reachable from the node running the helper (default port `3500`), and set `BEACON_URL` (or pass `--beacon-url`) if the beacon REST API listens elsewhere.
- Use `--validators-json` with a fixture if you want to rehearse the flow without touching live keys.

**Exit command fails with unknown flag**
- Client versions change CLI flags. If the auto-detected command fails,
  use the manual `ethdo` path shown in the output.
