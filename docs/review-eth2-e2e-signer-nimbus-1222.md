# Review: lane/eth2-e2e-signer-nimbus-1222-swarm (63b14d6)

Range reviewed: `master..63b14d6` (parent `e574125`).

## Verdict

**land** — the branch correctly fixes the broken Commit-Boost install (missing
upstream checksums manifest, signer requiring `CB_SIGNER_ADMIN_JWT` and a
`[[modules]]` entry), Nimbus's list-valued `payload-builder-url`, doctor
multi-port Beacon probing, and the matching E2E expectations.

## Fix made during review

- `c485339` `fix(doctor): probe Nimbus and Grandine REST ports from exports`:
  `probe_consensus_sync` read the Teku and Lodestar port variables but
  hardcoded 5052 for Nimbus/Grandine, ignoring `NIMBUS_REST_PORT` and
  `GRANDINE_REST_PORT` overrides. Added both and deduplicated the probe list.

## Relation to main

- No equivalent change exists on main; merge adds these fixes.
- Merging removes the Commit-Boost `checksums.txt` verification (and its
  assertion in `test_mev_implementations.sh`) added on main in `fd27de8`.
  That removal is correct: upstream Commit-Boost releases (verified against
  v0.11.1) publish only `.tar.gz` and `.tar.gz.sigstore.json` assets, no
  `checksums.txt`, so the main-branch download always failed.
- No other work on main is reverted or removed.

## Commands run

- `git diff master..63b14d6c314e3f73579277a679a40b9dc25960f4`
- `bash install/test/test_installer_security_assertions.sh`
- `bash install/test/test_security_hardening.sh` (with a temporary `/tmp`
  `unzip` shim because `unzip` is not installed in this container; the
  pre-existing safe-zip tests otherwise fail with rc=127)
- `bash install/mev/test_mev_implementations.sh`
- `bash install/test/test_doctor_service_drift.sh`
- `bash install/test/test_common_functions.sh`
- `bash -n` on all changed shell scripts; `shellcheck` project exclusions on
  the modified scripts
- Parsed `configs/nimbus/nimbus_base.toml` with Python `tomllib`
