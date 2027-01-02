# Script Testing Framework

This directory contains tests for the Ethereum node setup scripts.

## Testing Approaches

### 1. Docker-Based Testing (Recommended)

Run tests inside an isolated Docker container with **real system calls** - no mocks needed.

**run_1 structure validation (from repo root):**
```bash
docker build -t eth-node-test -f test/Dockerfile . && docker run --rm --privileged --user root eth-node-test /workspace/test/ci_test_run_1.sh
```

**run_1 E2E (actually runs run_1.sh - from repo root, requires Docker):**
```bash
./test/run_e2e.sh --phase=1
```
Note: E2E requires Docker. Use `SKIP_BUILD=true` to reuse existing image (e.g. in CI).

```bash
# Build and run all tests in Docker
cd test
docker-compose up --build test

# Run only lint tests (fast, no privileged mode needed)
docker-compose up --build lint

# Or use docker directly
docker build -t eth-node-test -f test/Dockerfile .
docker run --privileged eth-node-test
```

**Benefits:**
- Real system calls (apt, systemctl, ufw) in isolated environment
- No risk to host system
- Tests the actual installation behavior
- Reproducible environment

### 2. Local Testing with Mocks (Quick Checks)

For quick syntax and lint checks without Docker:

```bash
# Lint only (shellcheck + syntax) - safe, no system changes
./test/run_tests.sh --lint-only

# Unit tests with mock functions (no real system calls)
USE_MOCKS=true ./test/run_tests.sh --unit
```

## Devnet proof of the withdrawal-credential tools

`bash test/devnet/run_devnet_proof.sh` moves throwaway validators from 0x00 to 0x01 to 0x02 on a local chain; results in [devnet/EVIDENCE.md](devnet/EVIDENCE.md).

## Test Modes

| Mode | Command | System Calls | Use Case |
|------|---------|--------------|----------|
| Docker (full) | `docker-compose up test` | Real | Complete integration testing |
| Docker (lint) | `docker-compose up lint` | None | Quick CI checks |
| Local lint | `./run_tests.sh --lint-only` | None | Quick local checks |
| Local mocked | `USE_MOCKS=true ./run_tests.sh` | Mocked | Safe local testing |

## Directory Structure

```
test/
├── Dockerfile              # Container definition for isolated testing
├── docker-compose.yml      # Easy container management
├── docker_test.sh          # Test runner for Docker (real system calls)
├── run_tests.sh            # Test runner for local (supports mocks)
├── ci_test_run_1.sh        # run_1 structure validation
├── ci_test_run_1_e2e.sh    # run_1 E2E (executes run_1.sh, verifies results)
├── ci_test_docs_consistency.sh # Active docs link/legacy-reference consistency checks
├── ci_test_campaign_constants.sh # Bake-off measured-constant consistency across docs/frontend/deck (issue #230)
├── ci_test_pr_attribution.sh # PR/commit attribution contract: agent author + Chimera co-author trailer (issue #230)
├── prysm_checkpoint_smoke.sh # Optional live Prysm checkpoint-sync smoke
├── run_e2e.sh             # Wrapper: Docker + systemd + ci_test_e2e.sh (--phase=1|2)
├── lib/
│   ├── mock_functions.sh   # Mock implementations for safe local testing
│   └── test_utils.sh       # Shared test helpers (record_test, assert_*, shellcheck config)
├── results/                # Test output (gitignored)
└── README.md
```

## What Gets Tested

1. **Shellcheck** - Static analysis of all shell scripts
2. **Syntax** - Bash syntax validation
3. **Source paths** - Verify relative imports resolve correctly
4. **Function existence** - All required functions are defined
5. **Function behavior** - Unit tests for key functions
6. **System integration** - Real apt, ufw, systemctl calls (Docker only)
7. **Install script structure** - Proper shebang, sources, patterns
8. **run_1 E2E** - Actually executes run_1.sh and verifies user creation, SSH, firewall, handoff file, etc.
9. **Optional Prysm checkpoint smoke** - Verifies checkpoint bootstrap/fallback log behavior for Prysm (`test/prysm_checkpoint_smoke.sh`)

## CI Integration

GitHub Actions (`.github/workflows/ci.yml`) runs:

1. **Shellcheck** - Lints all shell scripts
2. **Docker Integration** - Lint (`run_tests.sh --lint-only`) + unit tests (`docker_test.sh`) in one job
3. **run_1.sh Structure** - Validates syntax, functions, SSH safety (no execution)
4. **run_1.sh E2E** - Actually runs run_1.sh and verifies results (systemd + openssh)
5. **run_2.sh Structure** - Validates run_2.sh structure, configs
6. **run_2.sh E2E** - Runs run_2.sh with default clients, verifies installs
7. **Docs Consistency** - Validates active docs local links and retired legacy reference absence
8. **e2e-client-matrix** - 6 client combos (besu+lighthouse+commit-boost, erigon+teku, etc.; geth+prysm in run-2-e2e)

### E2E Verification (No Tests Skipped)

- **relay_check**: Always `true` (no skip in Docker)
- **Commit-Boost signer**: No bypass in install. In CI, install enables signer but does not start it (keys not yet present). ci_test_e2e adds dummy keys, then enables and starts signer. Root cause fix, not skip.
- **Dummy validator keys** (lighthouse+commit-boost): Created by run_2 before Commit-Boost install so signer starts during install; failure = FAIL
- **Service active checks** (block on failure):
  - eth1, cl, validator (when present): `_verify_service_active` — fail if not running
  - MEV-Boost: `_verify_service_active "mev"` when E2E_MEV=mev-boost
  - Commit-Boost: PBS, signer, ETHGas (if present)
- **Caddy/Nginx**: Always installed and verified in Docker E2E (no skip)
- **Prysm checkpoint smoke (optional)**:
  - enable with `E2E_PRYSM_CHECKPOINT_SMOKE=true` when `E2E_CONS=prysm`
  - strict mode (`PRYSM_CHECKPOINT_REQUIRE_DOWNLOAD_LOG=true`) requires explicit checkpoint bootstrap log evidence
  - default E2E smoke mode uses `PRYSM_CHECKPOINT_REQUIRE_DOWNLOAD_LOG=false` to reduce false negatives from short log windows

### CI_E2E Skips (Infrastructure-Required Only)

These are not test bypasses — they reflect Docker/container limits:

| Skip | Reason |
|------|--------|
| UFW | Container lacks kernel modules for iptables/nftables |
| Security validation (run_2) | Phase 2 E2E does not run run_1; security_monitor absent |
| Snap/timedatectl (install_dependencies) | Snap and timedatectl do not work in Docker |
| Caddy minimal config | Default Caddy has no plugins; production uses dns/rate_limit |

### Gaps Addressed (2025-02)

Previously we only verified binaries installed and MEV services active. We now **block** on:
- **eth1, cl, validator** — must be running (not just registered)
- **MEV-Boost** — `mev` service must be active when E2E_MEV=mev-boost

### CI Test Scripts

| Script | Purpose | User |
|--------|---------|------|
| `ci_test_run_1.sh` | Validates run_1.sh structure, syntax, functions, basic ops | root |
| `ci_test_run_1_e2e.sh` | Executes run_1.sh and verifies results (run via run_e2e.sh --phase=1) | root |
| `ci_test_run_2.sh` | Validates run_2.sh structure, syntax, configs, Geth install | testuser |
| `ci_test_docs_consistency.sh` | Validates active doc links and retired legacy reference absence | n/a |
| `ci_test_campaign_constants.sh` | Validates measured bake-off constants (restart rate, cutoff date, history-mode caveat) agree across docs, operator guide, blog pages, and deck | n/a |
| `ci_test_pr_attribution.sh` | Validates commit author + Chimera co-author trailer per commit, and PR body `**Agent:**`/`**Co-authored-by:**` fields (AGENTS.md L6-7) | n/a |

**Note**: Full E2E testing with systemd services and snap packages requires special Docker setup. CI tests validate structure and components that work in standard Docker.

### Running CI Tests Locally

```bash
# Build and run all CI tests
docker build -t eth-node-test -f test/Dockerfile .

# Test run_1.sh structure (as root)
docker run --rm --privileged --user root eth-node-test /workspace/test/ci_test_run_1.sh

# Test run_1.sh E2E (runs run_1.sh, verifies results)
./test/run_e2e.sh --phase=1

# Test run_2.sh (as testuser)
docker run --rm --privileged eth-node-test /workspace/test/ci_test_run_2.sh

# Optional: run phase-2 E2E with Prysm checkpoint smoke enabled
E2E_CONSENSUS=prysm E2E_PRYSM_CHECKPOINT_SMOKE=true ./test/run_e2e.sh --phase=2
```

### Local non-root note for `ci_test_run_2.sh`

`ci_test_run_2.sh` must run as a non-root user. If your repo is under `/root`, non-root users cannot access it directly.

```bash
# Example workaround: run from a temp copy owned by a non-root user
TMP_REPO=/tmp/eth2-quickstart-ci-run2
rm -rf "$TMP_REPO"
cp -a /path/to/eth2-quickstart "$TMP_REPO"
chown -R youruser:youruser "$TMP_REPO"
su -s /bin/bash youruser -c "cd $TMP_REPO && bash test/ci_test_run_2.sh"
```

### Full End-to-End Testing

For complete E2E testing on a real server (not Docker):

```bash
# On a fresh Ubuntu 22.04 server:
sudo ./run_1.sh           # Phase 1: System setup (as root)
./run_2.sh                # Phase 2: Client installation (as LOGIN_UNAME user)
```

**Limitations in Docker**:
- `snap` packages (Go, certbot) don't work without special setup
- `systemd` services require privileged mode + systemd init
- Full E2E is best tested on actual VMs or servers

### run_1 E2E: Non-Interactive Setup

The run_1 E2E test executes `apt upgrade` which can pull in packages (postfix, cron, needrestart, tzdata) that prompt for configuration. To prevent hangs:

- **Dockerfile**: Pre-seeds debconf (postfix, cron, tzdata, needrestart) and sets `DPkg::options` for non-interactive config
- **ci_test_run_1_e2e.sh**: Re-applies debconf pre-seeds and apt.conf before running run_1.sh
- **CI**: the `run-1-e2e` job has a 15-minute timeout and is not `continue-on-error`, so E2E failures block the workflow

If E2E hangs, run locally with `./test/run_e2e.sh --phase=1` or `--phase=2` to debug.
