# Agent Collaboration Rules

<!-- SHARED_ATTRIBUTION_RULES_START -->
## Shared Attribution & Meta Learnings

- Commit author should be the active agent model identity.
- Commit trailer must include: `Co-authored-by: Chimera <chimera_defi@protonmail.com>`.
- PR description must include:
  - `**Agent:** <actual model name>`
  - `**Co-authored-by:** Chimera <chimera_defi@protonmail.com>`
- Never use placeholder model names; record the actual model used.
- Never push directly to `main`/`master`; use a feature branch and PR.
- Keep one task per PR for clear review and rollback.
- Verify before claiming complete: run relevant tests/lint/checks or explicitly note what was not run.
<!-- SHARED_ATTRIBUTION_RULES_END -->

## Completion Quality Gate (Mandatory)

Before marking any task complete, verify the change set against the repository's review and release standards.

- Run the relevant tests, lint checks, or CI-equivalent validation for the files you changed.
- Perform a security audit for any change that touches deployment, secrets, network exposure, or privilege boundaries.
- Perform a regression review for any change that can alter install flows, service behavior, or generated configs.
- If a required check could not run, say exactly what was skipped and why.

## Meta Learnings

- New `install/utils` helpers should be wired into `scripts/eth2qs.sh`, documented in `docs/SCRIPTS.md`, and covered by at least one structure or Docker smoke test.
- Validator exit helpers should reuse the local validator inventory path and delegate client-specific exit logic to `validator_manage.sh`.
- Validator entry helpers should prefer an explicit command template when the deposit CLI is not installed locally so operators still get a usable offline checklist.
- Withdrawal-change helpers should support a no-side-effect `--dry-run` preview and a fixture-backed smoke test path so agents can rehearse the workflow in the live geth + Prysm container before touching production keys.
- Treat PR descriptions as live metadata: update scope, dependencies, verification, and supersession notes whenever the head changes materially.
- Before closing a PR as superseded, prove coverage with ancestry for stacked commits and blob or semantic comparisons for copied work; record both head SHAs.
- Link review evidence with immutable commit-SHA URLs, and keep screenshots out of the merge tree unless durable documentation references them.
- Validate agent identity, required trailers, and PR attribution fields before the first push; late attribution repair rewrites downstream SHAs and checks.
- Re-read the live PR head before final review conclusions; cached review refs can become stale while a PR is still active.
- Never publish a disk/footprint figure without the lifecycle phase it was measured at (at snap-sync, steady-state, or partial @cap). A bare number caused both bake-off disk corrections: nethermind's ~251 GiB was pre-backfill, ethrex's ~467 GiB was mid-climb, and an EL can move ~4x between reporting synced and settling. If only one phase was captured, say which one.
- A green CI run does not mean the site published: GitHub Pages (`.github/workflows/pages.yml`, static export) serves eth2quickstart.com. It publishes once a day (cron 06:17 UTC; GitHub has started it 6 to 11 h later), not on merge (`gh workflow run pages.yml` publishes now), and a failed publish keeps serving the previous build at 200. Its Post-deploy smoke job checks the live commit SHA and the route list after each publish; if it fails, read that run's logs.
