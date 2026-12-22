#!/bin/bash
# Validate active documentation consistency.
# - no broken local markdown links in active docs
# - no references to explicitly retired legacy files/flags

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

FAILED=0
# docs/blog/*.md is a real, published doc directory (the bake-off operator guide lives
# there and campaign-constants.yml already guards it). A non-recursive docs/*.md glob
# silently excluded it, so nothing under docs/blog/ was ever link-checked.
# nullglob keeps an empty subdirectory from degrading to a literal unexpanded pattern.
shopt -s nullglob
ACTIVE_DOCS=(README.md docs/*.md docs/blog/*.md)
shopt -u nullglob
RETIREMENT_SCOPE_DOCS=()

log_info() {
    echo "[INFO] $1"
}

log_error() {
    echo "[ERROR] $1"
}

# Both checks below drive `rg`. Ripgrep is NOT preinstalled on GitHub's ubuntu-latest
# runners, and neither caller (ci.yml's docs-consistency job, shellcheck.yml) installed
# it. Because the link scan reads `rg` through a process substitution -- where a failure
# cannot trip errexit -- a missing rg made the loop iterate zero times and the script
# still exited 0, reporting "checks passed" while checking nothing at all. Fail closed
# instead: a dependency this check cannot run without must be an error, never a silent skip.
# Probe with --version rather than `command -v` alone: a shim that is present on PATH but
# non-functional fails the same way an absent binary does, and must be caught the same way.
require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1 || ! "$1" --version >/dev/null 2>&1; then
        log_error "Required command '$1' is missing or not functional; this check cannot run without it."
        log_error "Install it first (Debian/Ubuntu: sudo apt-get install -y $2)."
        exit 1
    fi
}

check_local_markdown_links() {
    log_info "Checking local markdown links in active docs..."

    local file raw line rest target path dir resolved

    while IFS= read -r file; do
        while IFS= read -r raw; do
            line="${raw%%:*}"
            rest="${raw#*:}"
            target="$(printf '%s\n' "$rest" | sed -nE 's/.*\]\(([^)]+)\).*/\1/p')"
            [[ -z "$target" ]] && continue

            # Ignore non-local link targets.
            if [[ "$target" =~ ^# ]] || [[ "$target" =~ ^https?:// ]] || [[ "$target" =~ ^mailto: ]]; then
                continue
            fi

            # Remove optional markdown title and anchor/query suffixes.
            path=$(echo "$target" | sed -E 's/[[:space:]]+"[^"]*"$//')
            path=${path%%#*}
            path=${path%%\?*}
            [[ -z "$path" ]] && continue

            dir=$(dirname "$file")
            resolved=$(realpath -m "$dir/$path")

            if [[ ! -e "$resolved" ]]; then
                log_error "$file:$line broken link: $target"
                FAILED=1
            fi
        done < <(rg -n '\[[^]]+\]\(([^)]+)\)' "$file")
    done < <(printf "%s\n" "${ACTIVE_DOCS[@]}")
}

check_retired_reference_absence() {
    log_info "Checking active docs do not reference retired legacy artifacts..."

    # Explicitly retired/obsolete references that should not appear in active docs.
    local retired_patterns=(
        'install/examples/run_prysm_checkpt_sync.sh'
        'checkpoint_ssz'
        'checkpoint-block'
    )

    local pattern match_file
    match_file="$(mktemp)"
    for pattern in "${retired_patterns[@]}"; do
        if rg -n "$pattern" "${RETIREMENT_SCOPE_DOCS[@]}" >"$match_file" 2>/dev/null; then
            log_error "Found retired reference pattern '$pattern' in active docs:"
            cat "$match_file"
            FAILED=1
        fi
    done
    rm -f "$match_file"
}

check_unimplemented_flag_advertising() {
    log_info "Checking removed --eip7002-exit flag is not advertised..."

    local hits rc=0
    hits=$(rg -n -- '--eip7002-exit' \
        README.md llms.txt llms-full.txt docs skills mcp_server scripts/eth2qs.sh \
        2>/dev/null) || rc=$?
    if [[ $rc -eq 0 ]]; then
        log_error "Found removed --eip7002-exit flag in active user/agent docs:"
        printf '%s\n' "$hits"
        FAILED=1
    elif [[ $rc -gt 1 ]]; then
        log_error "Could not scan active docs for --eip7002-exit (rg exit $rc)."
        FAILED=1
    fi
}

check_site_and_llms_consistency() {
    log_info "Checking site facts and llms references against the repo..."

    if ! python3 - "$PROJECT_ROOT" <<'PYEOF'
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
errors = []

def read(rel):
    return (root / rel).read_text(encoding="utf-8")

# 1. Repo links in llms.txt / llms-full.txt must resolve to tracked paths.
for rel in ("llms.txt", "llms-full.txt"):
    text = read(rel)
    for match in re.finditer(
        r"https://github\.com/chimera-defi/eth2-quickstart/(?:blob|raw)/master/([^)\s#]+)",
        text,
    ):
        target = match.group(1).rstrip(".,")
        if not (root / target).exists():
            errors.append(f"{rel}: broken repo link target: {target}")

# 2. Site documentation links must exist.
constants = read("frontend/lib/constants.ts")
doc_paths = set(re.findall(r"path:\s*'([^']+)'", constants))
for match in re.finditer(r"VALIDATOR_MANAGEMENT_DOC_PATH\s*=\s*'([^']+)'", constants):
    doc_paths.add(match.group(1))
for path in sorted(doc_paths):
    if not (root / path).exists():
        errors.append(f"frontend/lib/constants.ts: broken documentation link: {path}")

# 2b. Internal site routes referenced by the constants/quickstart must exist.
route_hrefs = set(re.findall(r"href:\s*'/([^']*)'", constants))
quickstart = read("frontend/app/quickstart/page.tsx")
route_hrefs.update(re.findall(r'href="/([^"]*)"', quickstart))
for href in sorted(route_hrefs):
    route = href.split("#", 1)[0].strip("/")
    target = root / "frontend/app" / route / "page.tsx" if route else root / "frontend/app/page.tsx"
    if not target.exists():
        errors.append(f"site internal link has no route: /{href}")

# 3. Client lists on the site must match installers and version feed.
exec_block = re.search(r"EXECUTION_CLIENTS\s*=\s*\[(.*?)\n\]", constants, re.S)
cons_block = re.search(r"CONSENSUS_CLIENTS\s*=\s*\[(.*?)\n\]", constants, re.S)
if not exec_block or not cons_block:
    errors.append("frontend/lib/constants.ts: could not parse client lists")
else:
    exec_names = re.findall(r"name:\s*'([^']+)'", exec_block.group(1))
    cons_names = re.findall(r"name:\s*'([^']+)'", cons_block.group(1))
    slug_map = {
        "Geth": "geth", "Erigon": "erigon", "Reth": "reth",
        "Nethermind": "nethermind", "Besu": "besu",
        "Nimbus-eth1": "nimbus_eth1", "Ethrex": "ethrex",
        "Prysm": "prysm", "Lighthouse": "lighthouse", "Teku": "teku",
        "Nimbus": "nimbus", "Lodestar": "lodestar", "Grandine": "grandine",
    }
    for name in exec_names:
        slug = slug_map.get(name)
        if not slug or not (root / "install/execution" / f"{slug}.sh").exists():
            errors.append(f"constants.ts: execution client has no installer: {name}")
    for name in cons_names:
        slug = slug_map.get(name)
        if not slug or not (root / "install/consensus" / f"{slug}.sh").exists():
            errors.append(f"constants.ts: consensus client has no installer: {name}")
    installed_el = {p.stem for p in (root / "install/execution").glob("*.sh")}
    installed_cl = {p.stem for p in (root / "install/consensus").glob("*.sh")}
    if {slug_map.get(n, "") for n in exec_names} != installed_el:
        errors.append("constants.ts: execution client list differs from install/execution")
    if {slug_map.get(n, "") for n in cons_names} != installed_cl:
        errors.append("constants.ts: consensus client list differs from install/consensus")

    network_stats = read("frontend/lib/network-stats.ts")
    alias = {"Nimbus-eth1": "Nimbus-EL", "Nimbus": "Nimbus-CL"}
    feed_names = set(re.findall(r"'([^']+)'\]", network_stats))
    for name in exec_names + cons_names:
        feed_name = alias.get(name, name)
        if feed_name not in feed_names:
            errors.append(f"network-stats.ts: missing client version feed for {name} ({feed_name})")
    for repo in (
        "erigontech/erigon",
        "besu-eth/besu",
        "lambdaclass/ethrex",
    ):
        if repo not in network_stats:
            errors.append(f"network-stats.ts: missing current repo {repo}")
    for old_repo in ("ledgerwatch/erigon", "hyperledger/besu"):
        if old_repo in network_stats:
            errors.append(f"network-stats.ts: still uses stale repo {old_repo}")

# 4. Wrapper commands named in llms files must exist in scripts/eth2qs.sh.
wrapper = read("scripts/eth2qs.sh")
for rel in ("llms.txt", "llms-full.txt"):
    text = read(rel)
    for cmd in sorted(set(re.findall(r"\./scripts/eth2qs\.sh\s+([a-z0-9-]+)", text))):
        if not re.search(rf"^\s*(?:[a-z0-9-]+\|)*{re.escape(cmd)}(?:\|[a-z0-9-]+)*\)", wrapper, re.M):
            errors.append(f"{rel}: wrapper command not implemented: {cmd}")

# 5. Quickstart must not tell manual users to put run_2 client selections in exports.sh.
if "export EXEC_CLIENT" in quickstart or "export CONS_CLIENT" in quickstart:
    errors.append("quickstart/page.tsx: advertises EXEC_CLIENT/CONS_CLIENT as exports.sh config")
if "config/user_config.env" not in quickstart:
    errors.append("quickstart/page.tsx: does not reference config/user_config.env")
if "Edit exports.sh with your settings" in constants:
    errors.append("constants.ts: manual flow still says to edit exports.sh for run_2.sh")

if errors:
    for error in errors:
        print(f"[ERROR] {error}", file=sys.stderr)
    sys.exit(1)
PYEOF
    then
        FAILED=1
    fi
}

init_doc_scopes() {
    local file
    for file in "${ACTIVE_DOCS[@]}"; do
        # Keep handoff as session memory, not product documentation.
        if [[ "$file" == "docs/agent-handoff.md" ]]; then
            continue
        fi
        RETIREMENT_SCOPE_DOCS+=("$file")
    done
}

require_cmd rg ripgrep
init_doc_scopes
check_local_markdown_links
check_retired_reference_absence
check_unimplemented_flag_advertising
check_site_and_llms_consistency

if [[ "$FAILED" -ne 0 ]]; then
    log_error "Docs consistency checks failed"
    exit 1
fi

log_info "Docs consistency checks passed"
