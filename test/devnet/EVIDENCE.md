# Devnet proof: 0x00 → 0x01 → 0x02

A local chain (geth 1.17.12, Prysm v7.5.0, ethstaker-deposit-cli v1.4.0, cast 1.11.0) with 64 throwaway validators. Every devnet listener is on 127.0.0.1.

```bash
bash test/devnet/run_devnet_proof.sh   # linux amd64, about 18 minutes
```

Last run: 2 January 2027, 03:56 UTC, **PASS**, against the tools at master commit `03acbbb994f50f637ff9a0420e30676760e5f790`.

## What passed

| Step | Done with | Seen on chain |
|---|---|---|
| Validator 0: 0x00 → 0x01 | `validator_withdrawal_changes.sh --generate`, `--submit` | 0x01 credentials |
| Validator 1: 0x00 → 0x01 | `prysm.sh prysmctl validator withdraw`, by hand | 0x01 credentials |
| Validator 3: 0x00 → 0x01 | signed from a saved `validator_list.sh --json` inventory (`--validators-json`), as the guide does offline | 0x01 credentials |
| Validator 0: 0x01 → 0x02 | `validator_manage.sh --consolidate` (source = target) | 0x02 credentials |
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
| Generate interrupted 0.5 s after start | No signed files; Python prints a traceback |
| Consolidation contract with no code | Refused |
| Consolidation with a key that is not the withdrawal address | Refused before sending |

The same change sent twice before it is applied is accepted both times; this is harmless.

## Devnet-only settings

`SHARD_COMMITTEE_PERIOD` is 4 epochs and the withdrawability delay 1 epoch; the consolidation churn limit is raised (with 64 validators the normal rules ignore every merge); geth runs with `--miner.gasprice 1`; the consolidation contract is passed in lowercase with `CONSOLIDATION_CHAIN=devnet`; signing uses `--force-online` because the test machine is online.

## Downloads

The script checks a SHA-256 for geth, the deposit CLI, Foundry and the Prysm binaries. It does not check `prysm.sh`, the deposit CLI source used to sign the starting 0x00 deposits, or the `uv` install of that package. It sets `PRYSM_ALLOW_UNVERIFIED_BINARIES=1` for its own binaries.

## Not covered

- Only Prysm with geth. Voluntary exits are not run.
- Sending a consolidation from your own hardware or browser wallet.
- A node that is still syncing (a mock test covers that refusal).
- The deposit CLI v1.4.0 cannot create 0x00 validators, so the 64 starting records are signed by a script using the same package.
- Mainnet waiting times.
