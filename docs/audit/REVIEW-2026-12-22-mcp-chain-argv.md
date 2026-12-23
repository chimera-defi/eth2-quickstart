# Review — MCP chain flag as two argv tokens (2026-12-22)

Range: `88b23d533b..HEAD` (`886314b sandbox result of ca-eq-mcp-1222`)
Branch: `lane/rv-ca-eq-mcp-1222-swarm`

## Scope

| File | Change |
|------|--------|
| `mcp_server/eth2qs_mcp_tools.py` | `_validate_chain` returns `["--chain", chain]` instead of `["--chain=<chain>"]` |
| `test/test_mcp_tools.py` | New test: asserts two-token form and that the wrapper accepts `plan --json --chain monad` |

## Defect analysis

The change fixes a real defect, not a style issue. `install/utils/plan.sh`
and `install/utils/ensure.sh` parse options with a `case "$1"` loop that only
handles the bare `--chain` token and rejects everything else via
`*) echo "Unknown option: $1"`. The old `--chain=<value>` form therefore
failed for every MCP call that passed a chain (`plan_json`, `ensure_preview`,
`ensure_apply`).

Verified directly against the wrapper:

```
$ ./scripts/eth2qs.sh plan --json --chain=ethereum
Unknown option: --chain=ethereum

$ ./scripts/eth2qs.sh plan --json --chain ethereum
{ "chain": "ethereum", ... }
```

No remaining `--chain=` construction feeds these scripts. Other `--chain=`
uses in the tree (`validator_create_common.sh`, `validator_withdrawal_changes.sh`)
target the deposit CLI, which is a separate interface and is untouched.

No data loss, leak, or logic regression found in the diff. The added test is
fixture-free and exercises the real wrapper, which is appropriate coverage.

## Verification

- `uv run --no-project python -m unittest test.test_mcp_tools -v` → 22 tests OK
- `uv run --no-project python -m unittest discover -s test -p "test_*.py"` → 82 tests OK
- Manual wrapper check above (rejected `--chain=`, accepted `--chain VALUE`)

Note: the repo has no `pyproject.toml`/`uv.lock`, so tests were run with
`uv run --no-project` rather than adding a project manifest.

## Verdict

VERDICT: land — the change corrects an argv mismatch that broke every
chain-scoped MCP call, and the touched and full Python suites pass.
