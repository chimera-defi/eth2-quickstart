# Devnet proof: 0x00 → 0x01 → 0x02

A local chain (geth 1.17.12, Prysm v7.5.0, ethstaker-deposit-cli v1.4.0, cast 1.11.0) with 64 throwaway validators. Every devnet listener is on 127.0.0.1.

```bash
bash test/devnet/run_devnet_proof.sh   # linux amd64, about 20 minutes
EL=nethermind bash test/devnet/run_devnet_proof.sh   # Nethermind instead of geth
```

Last run: 2 January 2027, **PASS** with geth and with Nethermind, script and tools at commit `f980f81321d99988a193cec3d78aaa1c0f95508b`. A later commit changes only the wording of the "beacon node is still syncing" error.

## Guided path

Validator 0 goes 0x00 → 0x01 → 0x02 with `credentials upgrade` alone, signing the switch as `--own-wallet`. The proof reads the printed `cast send` line, puts the test key in place of `--ledger` and sends it from a separate `cast`. Validator 5 does both steps in one run with `--paste-key`.

| Step (devnet, 3 s slots) | geth | Nethermind |
|---|---|---|
| First run: writes the offline inventory, says to sign offline (exit 3) | under 1 s | 1 s |
| Sign the change with the deposit CLI | 8 s | 25 s |
| Submit, until the chain reads 0x01 | 14 s | 18 s |
| Send the switch, until the command reads 0x02 back | 12 s | 12 s |
| One run, both steps (pasted key, validator 5) | 20 s | 15 s |

```text
[guided +22s] chain reads 0x01; send the printed fields from a separate cast (stands in for the wallet)
gasUsed              158922
Validator 0: credentials 0x02, withdrawal address 0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266, status active_ongoing, balance 32.000004 ETH
Error: Could not connect to Ledger device.
[ERROR] Could not read the ledger: unlock the device and open the Ethereum app. Nothing was sent.
Error: Could not connect to Trezor device.
[ERROR] Could not read the trezor: unlock the device and open the Ethereum app. Nothing was sent.
PASS: guided 0x00 -> 0x01 -> 0x02, merge, and wrong-key refusal (EL=geth)
```

## Nethermind

Nethermind 2.3.0 (`linux-x64` zip, SHA-256 checked) as execution client.

Nethermind loads the geth-style `genesis.json` written by `prysmctl`; the only change is a `0x` prefix on the account addresses (it refuses the file without it). The script stops unless Nethermind's block 0 hash equals geth's for that file and the four Pectra system contracts have code at block 0. Genesis is set 180 seconds ahead (geth: 10) because Nethermind is slow to start on a busy host. The block hash differs per run (new timestamp).

```text
Nethermind/v2.3.0+8b187c8c-fit/linux-x64/dotnet11.0.0
genesis hash: geth 0x8f5f12750346d167a5e80e8cc44b42715df022817efb79446faf103926bf9a98, nethermind 0x8f5f12750346d167a5e80e8cc44b42715df022817efb79446faf103926bf9a98
system contract 0x0000F90827F1C53a10cb7A02335B175320002935: 83 bytes at block 0
system contract 0x000F3df6D732807Ef1319fB7B8bB8522d0Beac02: 97 bytes at block 0
system contract 0x00000961Ef480Eb55e80D19ad83579A64c007002: 504 bytes at block 0
system contract 0x0000bbddc7ce488642fb579f8b00f3a590007251: 414 bytes at block 0
validator 0: cred=0x020000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb92266 balance=64012374876 status=active_ongoing
validator 1: cred=0x010000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb92266 balance=1566 status=withdrawal_possible
PASS: guided 0x00 -> 0x01 -> 0x02, merge, and wrong-key refusal (EL=nethermind)
```

## What passed

| Step | Done with | Seen on chain |
|---|---|---|
| Validator 0: 0x00 → 0x01 | `credentials change-prepare` on the inventory the first run wrote, then `credentials upgrade --changes-dir` | 0x01 credentials, before the switch is offered |
| Validator 5: 0x00 → 0x02 | one `credentials upgrade --changes-dir` run, key pasted | 0x02 credentials |
| Validator 1: 0x00 → 0x01 | `prysm.sh prysmctl validator withdraw`, by hand | 0x01 credentials |
| Validator 3: 0x00 → 0x01 | signed from a saved `validator_list.sh --json` inventory (`--validators-json`), as the guide does offline | 0x01 credentials |
| Validator 0: 0x01 → 0x02 | `credentials upgrade --own-wallet`, printed transaction sent from a separate `cast` | 0x02 credentials, read back by the command |
| Merge validator 1 into 0 | `validator_manage.sh --consolidate` | validator 0 holds 64.01 ETH; validator 1 is `withdrawal_possible` |

## Bad cases (the script fails if one of these is not refused)

| Case | Result |
|---|---|
| Merge before the source is old enough | Refused, nothing sent |
| Wrong mnemonic, wrong key index | Nothing signed |
| Address with a wrong checksum | Refused, nothing signed |
| Validator already 0x01 | Skipped, nothing signed |
| Same change sent again after it is applied | Refused: credentials no longer match |
| Beacon node unreachable at submit | Reported as rejected |
| Generate interrupted 0.5 s after start | No signed files |
| Consolidation contract with no code | Refused |
| Consolidation with a key that is not the withdrawal address | Refused before sending |
| `--ledger` and `--trezor` with no device | Refused, nothing sent |

## Devnet-only settings

`SHARD_COMMITTEE_PERIOD` is 4 epochs and the withdrawability delay 1 epoch; the consolidation churn limit is raised (with 64 validators the normal rules ignore every merge); geth runs with `--miner.gasprice 1`; the consolidation contract is passed in lowercase with `CONSOLIDATION_CHAIN=devnet`; signing uses `--force-online` because the test machine is online.

## Downloads

The script checks a SHA-256 for geth, Nethermind, the deposit CLI, Foundry and the Prysm binaries. It does not check `prysm.sh`, the deposit CLI source used to sign the starting 0x00 deposits, or the `uv` install of that package. It sets `PRYSM_ALLOW_UNVERIFIED_BINARIES=1` for its own binaries.

## Not covered

- Only Prysm, with geth or Nethermind. Voluntary exits are not run.
- A real hardware wallet or browser wallet. `--ledger` and `--trezor` were run with no device (and with a stand-in for `cast` in the mock tests); the Launchpad page was not run.
- A node that is still syncing (a mock test covers that refusal).
- The deposit CLI v1.4.0 cannot create 0x00 validators, so the 64 starting records are signed by a script using the same package.
- Mainnet waiting times.
