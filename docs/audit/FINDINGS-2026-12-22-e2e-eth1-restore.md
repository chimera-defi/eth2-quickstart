# Review: eth2-e2e-eth1-restore (88b23d533b..515df5a)

VERDICT: land - the change restores `eth1` on every exit path after it is stopped for the
loopback RPC-cache fixture, starts it exactly once, and adds no shellcheck or syntax
regression.

## Scope

- Single commit `515df5a` ("sandbox result of eth2-e2e-eth1-restore-1222").
- Only file touched: `test/ci_test_e2e.sh` (+12 / -2).

## What the diff does

- Adds the `eth1_stopped_for_fixture` flag (`test/ci_test_e2e.sh:74`).
- Adds `cleanup_rpc_cache_fixture()`: stops the RPC fixture, then, if `eth1` was stopped for
  it, runs `sudo systemctl start eth1` and clears the flag (`test/ci_test_e2e.sh:84-90`).
- Swaps the `EXIT` trap from `stop_rpc_cache_fixture` to `cleanup_rpc_cache_fixture`
  (`test/ci_test_e2e.sh:367`).
- Sets the flag right before stopping `eth1` (`test/ci_test_e2e.sh:404`) and calls the new
  cleanup explicitly at the end of the block (`test/ci_test_e2e.sh:507`).

## Findings

No real defects found.

Checked paths:

- **Normal completion** (`:507`): fixture is stopped, `eth1` started, flag cleared; the later
  `EXIT` trap is a no-op.
- **Early exits after `eth1` is stopped** (port still busy `:418`, fixture not ready `:448`,
  transport/HTTP/JSON failures `:467/:476/:482`, cache classification/hit `:495/:504`): the
  `EXIT` trap runs cleanup and restarts `eth1`.
- **Double invocation**: because the flag is cleared after a successful start, `eth1` is
  started at most once even though cleanup runs both explicitly and from the trap.
- **Ordering**: `stop_rpc_cache_fixture` kills and waits for the fixture before `eth1` is
  started, so the listening port is released first (`:76-90`, `:507`).
- **No stale-base damage / silent deletion**: the two removed lines are superseded by the new
  helper; the diff applies cleanly against the immediate parent and `git diff --check` is
  clean.

Non-blocking observations (not changed - outside the requested scope, no observable effect):

- `cl`/`validator` declare `eth1.service` as a `Requires=` dependency
  (`install/consensus/*.sh`), so stopping `eth1` also deactivates them; cleanup restarts only
  `eth1`. This block is the last step of the phase-2 script and `test/run_e2e.sh` tears the
  container down afterward, so nothing observes the difference. Adding client restarts could
  add flakiness for no benefit.
- `sudo systemctl start eth1` at `test/ci_test_e2e.sh:87` has no timeout and its failure is
  swallowed by `|| true`; a hung start could delay teardown. This mirrors the surrounding
  test code and was left as-is.

## Commands run

- `git diff 88b23d533b..HEAD` - reviewed the frozen diff.
- `git diff 88b23d533b..HEAD --check` - clean.
- `bash -n test/ci_test_e2e.sh` - pass.
- `shellcheck -x test/ci_test_e2e.sh` - only pre-existing `SC1091`/`SC2034`, identical on the
  base file at `88b23d5`.
- Focused harness sourcing the real cleanup functions (lines 73-90) with a stubbed `sudo`:
  - A: `eth1` stopped + live fixture -> `eth1` started exactly once, fixture killed, flag reset,
    second cleanup does not restart again.
  - B: `eth1` never stopped -> no start.
  - C: `EXIT` trap on a failure after the stop -> `eth1` started.
  - Result: PASS for all scenarios.

Not run: full `./test/run_e2e.sh --phase=2`. It needs the systemd Docker image and a real
multi-client install, and this host has no `systemctl`; the changed logic was exercised by the
harness above instead.
