# Devnet proof: 0x00 → 0x01 → 0x02

A local chain (geth 1.17.12, Prysm v7.5.0, ethstaker-deposit-cli v1.4.0, cast 1.11.0) with 64 throwaway validators. Everything listens on 127.0.0.1.

```bash
bash test/devnet/run_devnet_proof.sh   # linux amd64, about 15 minutes
```

Last run: 2 January 2027 (UTC+1), commit 1c2bcea, **PASS** (run twice).

## What passed

| Step | Done with | Seen on chain |
|---|---|---|
| Validator 0: 0x00 → 0x01 | `validator_withdrawal_changes.sh --generate`, `--submit` | 0x01 credentials |
| Validator 1: 0x00 → 0x01 | `prysm.sh prysmctl validator withdraw`, by hand | "Successfully published messages to update 1 withdrawal addresses." |
| Validator 0: 0x01 → 0x02 | `validator_manage.sh --consolidate` (source = target) | 0x02 credentials |
| Merge validator 1 into 0 | `validator_manage.sh --consolidate` | validator 0 holds 64 ETH; validator 1 is `withdrawal_possible` |

## Bad cases

| Case | Result |
|---|---|
| Wrong mnemonic, wrong key index | Nothing signed |
| Address with a wrong checksum | Refused |
| Validator already 0x01 | Nothing signed, but only after 30 s and with an unclear message |
| Same change sent twice before it is applied | Both accepted; harmless |
| Same change sent again after it is applied | Refused: credentials no longer match |
| Beacon node unreachable | Reported as failed |
| Generate interrupted | No files left; Python prints a traceback |
| Consolidation with a key that is not the withdrawal address | Refused before sending |

## Read this before a real merge

A merge sent before the source validator has been active for `SHARD_COMMITTEE_PERIOD` is mined (`status 1`) and then ignored by the chain; the tool still says it was submitted. Check the validator, not only the transaction.

## Devnet-only settings

`SHARD_COMMITTEE_PERIOD` and the withdrawability delay are 1 epoch; the consolidation churn limit is raised (with 64 validators the normal rules ignore every merge); geth runs with `--miner.gasprice 1`; the consolidation contract is passed in lowercase with `CONSOLIDATION_CHAIN=devnet`.

## Not covered

- A node that is still syncing (only an unreachable one).
- The deposit CLI v1.4.0 cannot create 0x00 validators, so the 64 starting records are signed by a script using the same package.
- Mainnet waiting times.
