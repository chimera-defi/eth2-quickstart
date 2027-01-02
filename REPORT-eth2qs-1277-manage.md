Defect 1: ALREADY HANDLED - validator_manage.sh:826-830 is_switch variable, lines 967-977 confirmation prompts, lines 1033-1037 post-tx messages all correctly distinguish self-consolidation (source==target) from merge (source!=target). Test 17 "self-consolidation wording separates switch from merge" passes.

Defect 2: ALREADY HANDLED - validator_manage.sh:887-905 consolidation_source_address() comparison shows both withdrawal addresses and requires explicit confirmation when they differ. Test 15 "merge with differing withdrawal addresses asks for confirmation" passes.

Defect 3: ALREADY HANDLED - validator_manage.sh:934-958 field display prints From/To/Value/Data; dry-run check at :957-960 occurs after field display. Tests 14+2 verify dry-run prints From/To/Value/Data for wallet signer.

Defect 4: ALREADY HANDLED - validator_manage.sh:1024-1031 receipt status check returns 1 on non-0x1/1 status; "Transaction submitted" at :1033-1037 only logged on success. Test 16 "reverted consolidation transaction is reported as failure" passes.

Defect 5: FIXED - validator_deploy.sh:410-415 removed --keystore-password option that passed password on command line (visible in ps). Password now read from ETHQS_KEYSTORE_PASSWORD env var or interactive prompt only (lines 478-494). Usage text updated. All 31 consolidation tests pass after fix.

Defect 6: NOT REAL - Thorough search found no log_error/log_warn calls inside $(...) substitutions in validator_manage.sh or validator_deploy.sh. log functions always output to stderr independently; command substitutions capture stdout only. All tests pass.

Changed files: install/utils/validator_deploy.sh (removed --keystore-password option, updated usage text)
Test results: bash test/run_tests.sh exits 0; shellcheck -x --exclude=SC2317,SC2329,SC1091,SC1090,SC2034,SC2031,SC2181 on changed shell files is clean.