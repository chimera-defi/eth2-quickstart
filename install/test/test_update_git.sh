#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

UPDATE_SCRIPT="$PROJECT_ROOT/install/utils/update_git.sh"

write_stub_common() {
    local repo="$1"
    mkdir -p "$repo/lib"
    cat > "$repo/lib/common_functions.sh" <<'SH'
log_info() { echo "[INFO] $*"; }
log_warn() { echo "[WARN] $*"; }
log_error() { echo "[ERROR] $*" >&2; }
ensure_directory() { mkdir -p "$1"; }
stop_all_services() { return 0; }
get_script_directories() {
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[1]}")" && pwd)"
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    export SCRIPT_DIR PROJECT_ROOT
}
SH
}

setup_repo() {
    local work="$1"
    local repo="$work/repo"
    mkdir -p "$repo/install/utils"
    cp "$UPDATE_SCRIPT" "$repo/install/utils/update_git.sh"
    write_stub_common "$repo"
    printf '# exports\n' > "$repo/exports.sh"
    printf '# run_1\n' > "$repo/run_1.sh"
    printf '# run_2\n' > "$repo/run_2.sh"
    printf 'orig\n' > "$repo/README.md"
    printf 'localbase\n' > "$repo/config.txt"
    git -C "$repo" init -q -b master
    git -C "$repo" config user.email test@example.com
    git -C "$repo" config user.name Test
    git -C "$repo" add .
    git -C "$repo" commit -qm init
    git init --bare -q "$work/remote.git"
    git -C "$repo" remote add origin "$work/remote.git"
    git -C "$repo" push -q -u origin master
}

clone_remote() {
    local work="$1"
    git clone -q "$work/remote.git" "$work/clone"
    git -C "$work/clone" config user.email test@example.com
    git -C "$work/clone" config user.name Test
}

test_abort_local_changes_before_switching_branch() {
    local work repo rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    git -C "$repo" checkout -qb feature
    printf 'localonly\n' >> "$repo/config.txt"

    bash "$repo/install/utils/update_git.sh" >"$work/out" 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]]
    [[ "$(git -C "$repo" branch --show-current)" == "feature" ]]
    grep -Fq 'localonly' "$repo/config.txt"
}

test_force_update_restores_tracked_local_changes() {
    local work repo
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    clone_remote "$work"
    printf 'upstream\n' >> "$work/clone/README.md"
    git -C "$work/clone" commit -qam upstream
    git -C "$work/clone" push -q origin master
    printf 'LOCALEDIT\n' >> "$repo/config.txt"

    bash "$repo/install/utils/update_git.sh" --force >"$work/out" 2>&1
    [[ "$(git -C "$repo" log -1 --format=%s)" == "upstream" ]]
    grep -Fq 'upstream' "$repo/README.md"
    grep -Fq 'LOCALEDIT' "$repo/config.txt"
}

test_force_update_keeps_colliding_untracked_file_in_stash() {
    local work repo rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    clone_remote "$work"
    printf 'upstream content\n' > "$work/clone/localfile.txt"
    git -C "$work/clone" add localfile.txt
    git -C "$work/clone" commit -qm upstream
    git -C "$work/clone" push -q origin master
    printf 'MY LOCAL UNTRACKED\n' > "$repo/localfile.txt"

    bash "$repo/install/utils/update_git.sh" --force >"$work/out" 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]]
    [[ "$(git -C "$repo" log -1 --format=%s)" == "upstream" ]]
    grep -Fq 'upstream content' "$repo/localfile.txt"
    git -C "$repo" show 'stash@{0}^3:localfile.txt' | grep -Fq 'MY LOCAL UNTRACKED'
    grep -Fq 'retained in git stash' "$work/out"
}

test_force_update_conflicting_pull_aborts_merge_and_restores() {
    local work repo rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    clone_remote "$work"
    printf 'upstream\n' > "$work/clone/README.md"
    git -C "$work/clone" commit -qam upstream
    git -C "$work/clone" push -q origin master
    git -C "$repo" config pull.rebase false
    printf 'local commit\n' > "$repo/README.md"
    git -C "$repo" commit -qam local
    printf 'LOCALEDIT\n' >> "$repo/config.txt"

    bash "$repo/install/utils/update_git.sh" --force >"$work/out" 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]]
    [[ ! -e "$repo/.git/MERGE_HEAD" ]]
    [[ "$(git -C "$repo" log -1 --format=%s)" == "local" ]]
    grep -Fq 'local commit' "$repo/README.md"
    grep -Fq 'LOCALEDIT' "$repo/config.txt"
}

test_force_update_conflicting_rebase_is_aborted_and_restores() {
    local work repo rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    clone_remote "$work"
    printf 'upstream\n' > "$work/clone/README.md"
    git -C "$work/clone" commit -qam upstream
    git -C "$work/clone" push -q origin master
    git -C "$repo" config pull.rebase true
    printf 'local commit\n' > "$repo/README.md"
    git -C "$repo" commit -qam local
    printf 'LOCALEDIT\n' >> "$repo/config.txt"

    bash "$repo/install/utils/update_git.sh" --force >"$work/out" 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]]
    [[ "$(git -C "$repo" branch --show-current)" == "master" ]]
    [[ "$(git -C "$repo" log -1 --format=%s)" == "local" ]]
    grep -Fq 'LOCALEDIT' "$repo/config.txt"
}

test_rollback_rejects_invalid_backup_name_without_deleting_root() {
    local work repo rc=0
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    mkdir -p "$work/home/eth2-quickstart-backups"
    printf '../outside\n' > "$work/home/eth2-quickstart-backups/latest_backup"

    HOME="$work/home" bash "$repo/install/utils/update_git.sh" --rollback >"$work/out" 2>&1 || rc=$?
    [[ "$rc" -ne 0 ]]
    [[ -f "$repo/README.md" ]]
    grep -Fq 'invalid backup name' "$work/out"
}

test_rollback_restores_backup() {
    local work repo
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    mkdir -p "$work/home/eth2-quickstart-backups/snap1"
    printf 'snap1\n' > "$work/home/eth2-quickstart-backups/latest_backup"
    printf 'RESTORED\n' > "$work/home/eth2-quickstart-backups/snap1/README.md"

    HOME="$work/home" bash "$repo/install/utils/update_git.sh" --rollback >"$work/out" 2>&1
    grep -Fq 'RESTORED' "$repo/README.md"
}

run_test "local changes abort before switching branch" test_abort_local_changes_before_switching_branch
run_test "forced update restores tracked local changes" test_force_update_restores_tracked_local_changes
run_test "forced update keeps colliding untracked file in stash" test_force_update_keeps_colliding_untracked_file_in_stash
run_test "forced update aborts a conflicting merge and restores changes" test_force_update_conflicting_pull_aborts_merge_and_restores
run_test "forced update aborts a conflicting rebase and restores changes" test_force_update_conflicting_rebase_is_aborted_and_restores
test_rollback_preserves_user_stash() {
    local work repo
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    mkdir -p "$work/home/eth2-quickstart-backups"
    cp -r "$repo" "$work/home/eth2-quickstart-backups/snap1"
    printf 'snap1\n' > "$work/home/eth2-quickstart-backups/latest_backup"
    local snap_head
    snap_head="$(git -C "$repo" rev-parse HEAD)"
    printf 'UPDATED\n' >> "$repo/README.md"
    git -C "$repo" -c user.name=t -c user.email=t@t commit -qam "update"
    printf 'STASHED\n' >> "$repo/config.txt"
    git -C "$repo" stash push -q -m "user stash"

    HOME="$work/home" bash "$repo/install/utils/update_git.sh" --rollback >"$work/out" 2>&1
    git -C "$repo" stash list | grep -Fq "user stash"
    [[ "$(git -C "$repo" rev-parse HEAD)" == "$snap_head" ]]
    [[ -z "$(git -C "$repo" -c core.fileMode=false status --porcelain --untracked-files=no)" ]]
    grep -Fq 'orig' "$repo/README.md"
}

run_test "rollback rejects invalid backup name without deleting root" test_rollback_rejects_invalid_backup_name_without_deleting_root
run_test "rollback restores backup" test_rollback_restores_backup
run_test "rollback preserves user stash" test_rollback_preserves_user_stash

test_rollback_with_unknown_backup_commit_changes_nothing() {
    local work repo
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    mkdir -p "$work/home/eth2-quickstart-backups"
    cp -r "$repo" "$work/home/eth2-quickstart-backups/snap1"
    printf 'snap1\n' > "$work/home/eth2-quickstart-backups/latest_backup"
    git -C "$work/home/eth2-quickstart-backups/snap1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "only in the backup"
    printf 'LOCAL\n' >> "$repo/README.md"

    if HOME="$work/home" bash "$repo/install/utils/update_git.sh" --rollback >"$work/out" 2>&1; then return 1; fi
    grep -Fq 'Nothing was changed' "$work/out"
    grep -Fq 'LOCAL' "$repo/README.md"
    [[ -d "$repo/.git" ]]
}
run_test "rollback with an unknown backup commit changes nothing" test_rollback_with_unknown_backup_commit_changes_nothing

test_rollback_from_detached_backup_keeps_live_branch() {
    local work repo
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN
    setup_repo "$work"
    repo="$work/repo"
    mkdir -p "$work/home/eth2-quickstart-backups"
    local branch snap_head
    branch="$(git -C "$repo" branch --show-current)"
    snap_head="$(git -C "$repo" rev-parse HEAD)"
    git -C "$repo" checkout -q --detach
    cp -r "$repo" "$work/home/eth2-quickstart-backups/snap1"
    printf 'snap1\n' > "$work/home/eth2-quickstart-backups/latest_backup"
    git -C "$repo" checkout -q "$branch"
    printf 'UPDATED\n' >> "$repo/README.md"
    git -C "$repo" -c user.name=t -c user.email=t@t commit -qam "update"

    HOME="$work/home" bash "$repo/install/utils/update_git.sh" --rollback >"$work/out" 2>&1 || return 1
    [[ "$(git -C "$repo" branch --show-current)" == "$branch" ]] || return 1
    [[ "$(git -C "$repo" rev-parse HEAD)" == "$snap_head" ]]
}
run_test "rollback from a detached backup keeps the live branch" test_rollback_from_detached_backup_keeps_live_branch

print_summary
