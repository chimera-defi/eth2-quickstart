#!/bin/bash
# Pre-commit checks matching shellcheck.yml. Run before pushing.
# Usage: ./scripts/pre-commit.sh
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR/.."

echo "=== Shellcheck + syntax ==="
./test/run_tests.sh --lint-only

echo "=== Shebang check ==="
failed=0
find_sh_files() {
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git ls-files '*.sh'
  else
    find . -name "*.sh" -type f \
      ! -path "./.git/*" \
      ! -path "./frontend/node_modules/*" \
      ! -path "./frontend/.next/*"
  fi
}

while IFS= read -r f; do
  head -1 "$f" | grep -q "^#!/" || { echo "❌ $f lacks shebang"; failed=1; }
done < <(find_sh_files)
[[ $failed -eq 1 ]] && exit 1

echo "=== Dependency validation ==="
failed=0
while IFS= read -r script; do
  script_dir=$(dirname "$script")
  while IFS= read -r line; do
    sf=$(echo "$line" | sed -n 's/.*source[[:space:]]*["\x27]*\([^"'\''[:space:]]*\)["\x27]*.*/\1/p')
    [[ -z "$sf" ]] || [[ "$sf" == \$* ]] || [[ "$sf" == *\$* ]] && continue
    [[ "$sf" == ~/* ]] || [[ "$sf" == /dev/null ]] || [[ "$sf" == *cargo/env* ]] && continue
    if [[ "$sf" == ./* ]] || [[ "$sf" == ../* ]]; then
      res=$(cd "$script_dir" && realpath "$sf" 2>/dev/null || echo "")
    else
      res="$sf"
    fi
    if [[ -n "$res" ]] && [[ ! -f "$res" ]]; then
      echo "❌ $script sources missing: $sf"; failed=1
    fi
  done < <(grep -n '^[[:space:]]*source[[:space:]]' "$script" 2>/dev/null || true)
done < <(find_sh_files)
[[ $failed -eq 1 ]] && exit 1

echo "=== run_1/run_2 structure ==="
for s in run_1.sh run_2.sh; do
  [[ -f "$s" ]] || continue
  grep -q "source.*exports.sh" "$s" || { echo "❌ $s must source exports.sh"; exit 1; }
done

echo "=== Common functions unit tests ==="
bash install/test/test_common_functions.sh
bash install/test/test_stats_read_only.sh
bash install/test/test_repair_safe_actions.sh
bash install/test/test_stats_json_contract.sh
bash install/test/test_monitor_contracts.sh
bash install/test/test_host_cleanup.sh
bash install/test/test_cve_2026_98432_mitigation.sh
bash install/test/test_doctor_service_drift.sh
bash install/test/test_ensure_dispatch.sh
bash install/test/test_plan_json.sh
echo "=== CLI entrypoint and monitor/debug Python tests ==="
env PYTHONPATH=test python3 -m unittest test_cli_entrypoints test_monitor_report test_debug_json
bash install/test/test_install_planner.sh
bash install/test/test_check_service_status.sh
bash install/test/test_installer_security_assertions.sh

echo "=== Bakeoff data-dirs sync check ==="
bash test/bakeoff/test_data_dirs_sync.sh

echo "=== Docs consistency ==="
bash test/ci_test_docs_consistency.sh

echo "=== Rehearsal port handling ==="
bash test/rehearsal/test_run_rehearsal_ports.sh

echo "=== Campaign constants consistency ==="
bash test/ci_test_campaign_constants.sh

echo "=== Nethermind history-mode regression fixtures ==="
bash test/ci_test_nethermind_history_modes.sh

echo "=== PR attribution (commit-side; PR body checked in CI, not here) ==="
BASE_REF=""
if git rev-parse --verify origin/master >/dev/null 2>&1; then
  BASE_REF="origin/master"
elif git rev-parse --verify origin/main >/dev/null 2>&1; then
  BASE_REF="origin/main"
fi
if [[ -n "$BASE_REF" ]] && [[ "$(git rev-parse HEAD)" != "$(git rev-parse "$BASE_REF")" ]]; then
  ATTR_RECORD=$(mktemp)
  trap 'rm -f "$ATTR_RECORD"' EXIT
  git log -z --format='%H%x1f%an%x1f%ae%x1f%B' "$BASE_REF"..HEAD > "$ATTR_RECORD"
  if [[ -s "$ATTR_RECORD" ]]; then
    bash test/ci_test_pr_attribution.sh --commits "$ATTR_RECORD"
  else
    echo "No commits ahead of $BASE_REF — skipping."
  fi
else
  echo "No divergent commits from a known base branch — skipping."
fi

echo "=== Agent skill checks ==="
bash test/ci_test_skill_structure.sh
bash test/ci_test_skill_command_mapping.sh
bash test/ci_test_skill_safety.sh
bash test/ci_test_skill_distribution.sh
bash test/ci_test_skill_install_e2e.sh
bash test/ci_test_mcp_server.sh

echo "✅ Pre-commit checks passed."
