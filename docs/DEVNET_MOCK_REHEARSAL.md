# Devnet Mock Rehearsal

Mock-only rehearsal of the validator credential/consolidation flow. No real
network, keys, or spend: the beacon (`:19000`) and execution (`:19001`) endpoints
are `test/rehearsal/mock_chain.py`, `deposit`/`cast`/`ethdo` are fakes on `PATH`,
and the mnemonic/key are public test vectors.

## Commands run

```bash
grep -ri devnet . --exclude-dir=.git   # test/rehearsal/{mock_chain.py,run_rehearsal.sh}, eth2qs_rehearsal.txt, docs
bash test/rehearsal/test_run_rehearsal_ports.sh
bash test/rehearsal/run_rehearsal.sh   # writes eth2qs_rehearsal.txt
bash test/rehearsal/test_run_rehearsal_transcript.sh
bash test/run_tests.sh --integration   # mock-backed suite
```

## Real output

```
PASS: port 19000 in use reported without overclaiming
PASS: port 19001 in use reported without overclaiming
PASS: TIME_WAIT on mock ports is not treated as an active listener
wrote eth2qs_rehearsal.txt
PASS: rehearsal transcript matches eth2qs_rehearsal.txt
Total tests run: 610
  Passed: 609
  Failed: 0
  Skipped: 1
```

The rehearsal exercises audit -> check-address -> 0x00->0x01 change
(generate+submit) -> re-audit -> 0x01->0x02 self-upgrade -> merge -> `ethdo`
passthrough -> final audit. Final audit: `100` is `0x02 active_ongoing`, `101`
is `0x01 active_exiting`, `102` stays `0x01 active_ongoing`.

## Fix landed

The change-file name embeds a unix timestamp, so every run rewrote the
committed transcript. The timestamp is now masked
(`bls_to_execution_change-<timestamp>.json`), and
`test_run_rehearsal_transcript.sh` reruns the rehearsal and diffs against
`eth2qs_rehearsal.txt`; it is wired into the shellcheck workflow.

## What remains

- The docker/systemd E2E (`test/run_e2e.sh`) is not part of this mock run.
- `prysm_checkpoint_smoke.sh` is skipped unless `ENABLE_PRYSM_CHECKPOINT_SMOKE=true`.
- Mock ports are fixed (19000/19001), so rehearsal runs cannot be parallel.
