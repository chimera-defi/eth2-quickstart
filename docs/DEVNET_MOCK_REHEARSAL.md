# Devnet Mock Rehearsal

Mock-only rehearsal of the validator credential/consolidation flow. No real
network, keys, or spend: the beacon (`:19000`) and execution (`:19001`) endpoints
are `test/rehearsal/mock_chain.py`, `cast` and `ethdo` are fakes on `PATH`, and
the mnemonic/key are public test vectors.

## Commands run

```bash
bash test/rehearsal/test_run_rehearsal_ports.sh
bash test/rehearsal/run_rehearsal.sh   # writes eth2qs_rehearsal.txt
bash test/rehearsal/test_run_rehearsal_transcript.sh
shellcheck test/rehearsal/run_rehearsal.sh test/rehearsal/test_run_rehearsal_transcript.sh
```

The transcript runs the mock stack through all four stages for three
`<10` validators that start with `0x00` credentials:

1. `scripts/eth2qs.sh credentials audit` shows all three as `0x00`.
2. `scripts/eth2qs.sh do validator withdrawalcredentials ...` prepares and
   submits the `0x00 -> 0x01` BLS-to-execution changes through
   `install/utils/ethdo_passthrough.sh` with the mocked `ethdo`; the fake
   submits to the mock beacon pool and flips the mock validators to `0x01`.
3. `install/utils/validator_manage.sh --consolidate --dry-run` previews the
   `0x01 -> 0x02` self-upgrade and `install/utils/validator_manage.sh
   --consolidate --yes` submits it against the mock (the merge of validator
   `101` into the new `0x02` target is also exercised through the same path).
4. The final `scripts/eth2qs.sh credentials audit` shows `100` as
   `0x02 active_ongoing`, `101` as `0x01 active_exiting`, and `102` as
   `0x01 active_ongoing`.

No `dry-run only` or `not yet available` placeholder remains in the transcript:
the only dry-run output is the explicit `--consolidate --dry-run` preview, and
the submit step below it performs the mocked transaction.

## Real output

```
PASS: port 19000 in use reported without overclaiming
PASS: port 19001 in use reported without overclaiming
PASS: TIME_WAIT on mock ports is not treated as an active listener
wrote eth2qs_rehearsal.txt
PASS: rehearsal transcript matches eth2qs_rehearsal.txt
```

## Transcript highlights

```
## Step 3a: ethdo passthrough change-prepare (0x00 -> 0x01)
$ ./scripts/eth2qs.sh do validator withdrawalcredentials --validators=100,101,102 --withdrawal-address 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 --mnemonic-file <tmp>/mnemonic.txt --out-dir <tmp>/ethdo-changes
Prepared 100,101,102 BLS-to-execution change(s) with ethdo (fake) for 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266

## Step 3b: ethdo passthrough change-submit (0x00 -> 0x01)
$ ./scripts/eth2qs.sh do validator withdrawalcredentials --submit --changes-dir <tmp>/ethdo-changes --connection http://127.0.0.1:19000
Submitted 3 BLS-to-execution change(s) to http://127.0.0.1:19000 (HTTP 200)
```

```
## Step 5a: consolidate-prepare via validator_manage.sh --consolidate --dry-run (self-upgrade 0x01 -> 0x02)
$ ./install/utils/validator_manage.sh --consolidate --dry-run --el-rpc http://127.0.0.1:19001 --source-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001 --target-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001
...
[INFO] Dry run requested. No keystore import or transaction will be sent.

## Step 5b: consolidate-submit via validator_manage.sh --consolidate (self-upgrade)
$ ./install/utils/validator_manage.sh --consolidate --el-rpc http://127.0.0.1:19001 --source-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001 --target-pubkey 0xabc100000000000000000000000000000000000000000000000000000000000000000000000000000000000000000001 --yes
...
[INFO] Submitting consolidation transaction via temporary keystore...
tx sent: status 1 (success)  [fake cast]
[INFO] Transaction submitted. Monitor the source validator for a pending exit.
```

## Fix landed

The rehearsal now uses the mocked `ethdo` passthrough for the `0x00 -> 0x01`
BLS change prepare/submit and calls `validator_manage.sh --consolidate`
directly for the `0x01 -> 0x02` prepare/submit steps. Its output is deterministic
(no timestamps or raw temp paths), `eth2qs_rehearsal.txt` is regenerated in the
same run, and `test_run_rehearsal_transcript.sh` reruns and diffs it.

## What remains

- The docker/systemd E2E (`test/run_e2e.sh`) is not part of this mock run.
- `prysm_checkpoint_smoke.sh` is skipped unless `ENABLE_PRYSM_CHECKPOINT_SMOKE=true`.
- Mock ports are fixed (19000/19001), so rehearsal runs cannot be parallel.
- The `ethdo` and `cast` binaries are fakes; no real ethdo flags are validated
  beyond the rehearsal's prepare/submit arguments.
