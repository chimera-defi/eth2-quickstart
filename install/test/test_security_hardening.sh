#!/bin/bash
# Security regression tests for file extraction, secrets handling, and safe temp files.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=./lib/test_harness.sh
source "$SCRIPT_DIR/lib/test_harness.sh"

# shellcheck source=../../lib/common_functions.sh
source "$PROJECT_ROOT/lib/common_functions.sh"

test_extract_archive_rejects_tar_path_traversal() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp" <<'PY'
import io, sys, tarfile
root = sys.argv[1]
with tarfile.open(root + "/evil.tar.gz", "w:gz") as tf:
    data = b"escaped\n"
    info = tarfile.TarInfo("../escaped_tar")
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
PY
    if extract_archive "$tmp/evil.tar.gz" "$tmp/dest" >/dev/null 2>&1; then
        echo "extract_archive accepted a tar with ../ member"
        return 1
    fi
    if [[ -e "$tmp/escaped_tar" ]]; then
        echo "tar path traversal wrote outside destination"
        return 1
    fi
}

test_extract_archive_rejects_zip_path_traversal() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp" <<'PY'
import sys, zipfile
root = sys.argv[1]
with zipfile.ZipFile(root + "/evil.zip", "w") as zf:
    zf.writestr("../escaped_zip", "escaped\n")
PY
    if extract_archive "$tmp/evil.zip" "$tmp/dest" >/dev/null 2>&1; then
        echo "extract_archive accepted a zip with ../ member"
        return 1
    fi
    if [[ -e "$tmp/escaped_zip" ]]; then
        echo "zip path traversal wrote outside destination"
        return 1
    fi
}

test_extract_archive_rejects_zip_symlink_escape_relative_and_absolute() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp" <<'PY'
import stat, sys, zipfile
root = sys.argv[1]
for name, target in (("evil-rel.zip", "../../escaped_zip_link"), ("evil-abs.zip", "/etc/passwd")):
    with zipfile.ZipFile(root + "/" + name, "w") as zf:
        info = zipfile.ZipInfo("pkg/link")
        info.create_system = 3
        info.external_attr = (stat.S_IFLNK | 0o777) << 16
        zf.writestr(info, target)
PY
    for archive in "$tmp/evil-rel.zip" "$tmp/evil-abs.zip"; do
        if extract_archive "$archive" "$tmp/dest" >/dev/null 2>&1; then
            echo "extract_archive accepted an unsafe zip symlink: $archive"
            return 1
        fi
    done
    [[ ! -L "$tmp/dest/pkg/link" ]]
}

test_extract_archive_rejects_zip_chained_symlink_escape() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp/evil.zip" <<'PY'
import stat, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    for name, target in (("pkg/b", ".."), ("pkg/a", "b/..")):
        info = zipfile.ZipInfo(name)
        info.create_system = 3
        info.external_attr = (stat.S_IFLNK | 0o777) << 16
        zf.writestr(info, target)
PY
    if extract_archive "$tmp/evil.zip" "$tmp/dest" >/dev/null 2>&1; then
        echo "extract_archive accepted chained zip symlinks escaping the destination"
        return 1
    fi
    [[ ! -L "$tmp/dest/pkg/a" ]]
}

test_extract_archive_allows_safe_zip_symlink() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp/safe-link.zip" <<'PY'
import stat, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    zf.writestr("nethermind", "binary\n")
    info = zipfile.ZipInfo("Nethermind.Runner")
    info.create_system = 3
    info.external_attr = (stat.S_IFLNK | 0o777) << 16
    zf.writestr(info, "nethermind")
PY
    extract_archive "$tmp/safe-link.zip" "$tmp/dest" >/dev/null 2>&1
    [[ -L "$tmp/dest/Nethermind.Runner" ]]
    [[ "$(readlink "$tmp/dest/Nethermind.Runner")" == "nethermind" ]]
}

test_extract_archive_rejects_strip_components_symlink_escape() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest" "$tmp/evil"
    python3 - "$tmp/evil.tar.gz" <<'PYTEST'
import io, sys, tarfile
path = sys.argv[1]
with tarfile.open(path, "w:gz") as tf:
    sym = tarfile.TarInfo("pkg/a/link")
    sym.type = tarfile.SYMTYPE
    sym.linkname = "../../evil"
    tf.addfile(sym)
    data = b"escaped\n"
    info = tarfile.TarInfo("pkg/a/link/pwned")
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
PYTEST
    if extract_archive "$tmp/evil.tar.gz" "$tmp/dest" 1 >/dev/null 2>&1; then
        echo "extract_archive accepted a symlink that escapes after --strip-components"
        return 1
    fi
    if [[ -e "$tmp/evil/pwned" ]]; then
        echo "stripped archive symlink wrote outside destination"
        return 1
    fi
}

test_extract_archive_rejects_stripped_hardlink_traversal() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp/evil.tar.gz" <<'PYTEST'
import io, sys, tarfile
path = sys.argv[1]
with tarfile.open(path, "w:gz") as tf:
    data = b"ok\n"
    info = tarfile.TarInfo("pkg/outside")
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
    link = tarfile.TarInfo("pkg/a/link")
    link.type = tarfile.LNKTYPE
    link.linkname = "../pkg/outside"
    tf.addfile(link)
PYTEST
    if extract_archive "$tmp/evil.tar.gz" "$tmp/dest" 1 >/dev/null 2>&1; then
        echo "extract_archive accepted a traversal hardlink target after --strip-components"
        return 1
    fi
    [[ ! -e "$tmp/dest/a/link" ]]
}

test_extract_archive_rejects_chained_symlink_escape() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp/evil.tar.gz" <<'PYTEST'
import sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as tf:
    root = tarfile.TarInfo("pkg/b")
    root.type = tarfile.SYMTYPE
    root.linkname = ".."
    tf.addfile(root)
    escape = tarfile.TarInfo("pkg/a")
    escape.type = tarfile.SYMTYPE
    escape.linkname = "b/.."
    tf.addfile(escape)
PYTEST
    if extract_archive "$tmp/evil.tar.gz" "$tmp/dest" >/dev/null 2>&1; then
        echo "extract_archive accepted chained symlinks escaping the destination"
        return 1
    fi
    if [[ -L "$tmp/dest/pkg/a" ]]; then
        echo "chained symlink escape was extracted"
        return 1
    fi
}

test_extract_archive_still_extracts_safe_archives() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest" "$tmp/src/pkg"
    printf 'ok\n' > "$tmp/src/pkg/file.txt"
    python3 - "$tmp" <<'PY'
import sys, zipfile
root = sys.argv[1]
with zipfile.ZipFile(root + "/safe.zip", "w") as zf:
    zf.write(root + "/src/pkg/file.txt", "pkg/file.txt")
PY
    extract_archive "$tmp/safe.zip" "$tmp/dest" >/dev/null 2>&1
    [[ -f "$tmp/dest/pkg/file.txt" ]]
}

test_extract_archive_accepts_zip_relative_symlink() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp/ok.zip" <<'PYTEST'
import stat, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    zf.writestr("nethermind", "bin\n")
    link = zipfile.ZipInfo("Nethermind.Runner")
    link.external_attr = (stat.S_IFLNK | 0o777) << 16
    zf.writestr(link, "nethermind")
PYTEST
    extract_archive "$tmp/ok.zip" "$tmp/dest" >/dev/null 2>&1 || return 1
    [[ -L "$tmp/dest/Nethermind.Runner" && "$(readlink "$tmp/dest/Nethermind.Runner")" == "nethermind" ]]
}

test_extract_archive_rejects_zip_symlink_escape() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp/evil.zip" <<'PYTEST'
import stat, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    link = zipfile.ZipInfo("pkg/up")
    link.external_attr = (stat.S_IFLNK | 0o777) << 16
    zf.writestr(link, "../..")
PYTEST
    if extract_archive "$tmp/evil.zip" "$tmp/dest" >/dev/null 2>&1; then
        echo "extract_archive accepted a zip symlink escaping the destination"
        return 1
    fi
    [[ ! -e "$tmp/dest/pkg/up" ]]
}

test_extract_archive_rejects_zip_write_through_symlink() {
    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/dest"
    python3 - "$tmp/evil.zip" <<'PYTEST'
import stat, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    link = zipfile.ZipInfo("d")
    link.external_attr = (stat.S_IFLNK | 0o777) << 16
    zf.writestr(link, "../..")
    zf.writestr("d/escaped_zip", "escaped\n")
PYTEST
    if extract_archive "$tmp/evil.zip" "$tmp/dest" >/dev/null 2>&1; then
        echo "extract_archive accepted a zip member written through an escaping symlink"
        return 1
    fi
    [[ ! -e "$tmp/escaped_zip" ]]
}

test_ensure_jwt_secret_hardens_existing_permissions() {
    local tmp jwt_dir jwt_file
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    jwt_dir="$tmp/secrets"
    jwt_file="$jwt_dir/jwt.hex"
    mkdir -p "$jwt_dir"
    chmod 755 "$jwt_dir"
    printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$jwt_file"
    chmod 644 "$jwt_file"
    ensure_jwt_secret "$jwt_file" >/dev/null
    [[ "$(stat -c %a "$jwt_dir")" == "700" ]]
    [[ "$(stat -c %a "$jwt_file")" == "600" ]]
    grep -q '^0123456789abcdef' "$jwt_file"
}

test_ensure_jwt_secret_creates_private_secret() {
    local tmp jwt_dir jwt_file
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    jwt_dir="$tmp/newsecrets"
    jwt_file="$jwt_dir/jwt.hex"
    ensure_jwt_secret "$jwt_file" >/dev/null
    [[ -f "$jwt_file" ]]
    [[ "$(stat -c %a "$jwt_dir")" == "700" ]]
    [[ "$(stat -c %a "$jwt_file")" == "600" ]]
    [[ "$(wc -c < "$jwt_file")" -eq 65 ]]
}

test_ensure_jwt_secret_rejects_symlink() {
    local tmp jwt_dir jwt_file target
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    jwt_dir="$tmp/secrets"
    jwt_file="$jwt_dir/jwt.hex"
    target="$tmp/outside.txt"
    mkdir -p "$jwt_dir"
    printf 'do-not-touch\n' > "$target"
    ln -s "$target" "$jwt_file"
    if ensure_jwt_secret "$jwt_file" >/dev/null 2>&1; then
        echo "ensure_jwt_secret accepted a symlink"
        return 1
    fi
    [[ "$(cat "$target")" == "do-not-touch" ]]
}

test_github_latest_release_keeps_token_out_of_argv() {
    local tmp args_log config_log count_file config_path output token="ghp_supersecrettoken123"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    mkdir -p "$tmp/bin"
    args_log="$tmp/curl.args"
    config_log="$tmp/curl.config"
    count_file="$tmp/curl.count"
    cat > "$tmp/bin/curl" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$MOCK_CURL_ARGS_LOG"
prev=""
for arg in "$@"; do
    if [[ "$prev" == "--config" ]]; then
        printf 'CONFIG_PATH=%s\n' "$arg" >> "$MOCK_CURL_CONFIG_LOG"
        if [[ ! -f "$arg" ]]; then
            echo "missing config file $arg" >> "$MOCK_CURL_CONFIG_LOG"
            exit 26
        fi
        printf 'CONFIG_CONTENT=%s\n' "$(cat "$arg")" >> "$MOCK_CURL_CONFIG_LOG"
    fi
    prev="$arg"
done
n=$(cat "$MOCK_CURL_COUNT" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$MOCK_CURL_COUNT"
if [[ "$n" -eq 1 ]]; then
    exit 22
fi
printf '{"tag_name":"v9.8.7"}\n'
SH
    printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sleep"
    chmod +x "$tmp/bin/curl" "$tmp/bin/sleep"
    output="$(MOCK_CURL_ARGS_LOG="$args_log" MOCK_CURL_CONFIG_LOG="$config_log" MOCK_CURL_COUNT="$count_file" PATH="$tmp/bin:$PATH" GITHUB_TOKEN="$token" github_latest_release_json "owner/repo")"
    printf '%s' "$output" | grep -q '"tag_name":"v9.8.7"' || return 1
    if grep -Fq "$token" "$args_log"; then
        echo "auth token leaked into curl argv: $(cat "$args_log")"
        return 1
    fi
    grep -Fq -- "--config" "$args_log" || return 1
    if [[ "$(grep -Fc "Authorization: Bearer $token" "$config_log" 2>/dev/null || true)" -lt 2 ]]; then
        echo "auth header missing on a curl attempt:"
        cat "$config_log"
        return 1
    fi
    config_path="$(sed -n 's/^CONFIG_PATH=//p' "$config_log" | head -1)"
    if [[ -n "$config_path" && -e "$config_path" ]]; then
        echo "temporary curl config was not removed: $config_path"
        return 1
    fi
    return 0
}

test_tcp_port_probe_does_not_eval_host() {
    local tmp marker
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    marker="$tmp/pwned"
    if _check_tcp_port_listening "127.0.0.1; touch $marker; #" 1 >/dev/null 2>&1; then
        echo "malicious host unexpectedly reported as listening"
        return 1
    fi
    if [[ -e "$marker" ]]; then
        echo "host string executed shell command"
        return 1
    fi
    if _check_tcp_port_listening "127.0.0.1" "not-a-port" >/dev/null 2>&1; then
        echo "invalid port unexpectedly accepted"
        return 1
    fi
}

test_privileged_scripts_avoid_predictable_tmp_paths() {
    local ok=0 file pattern
    local -a checks=(
        "install/security/nginx_harden.sh|/tmp/nginx-proxy.conf"
        "install/security/nginx_harden.sh|/tmp/jail.local"
        "install/security/nginx_harden.sh|/tmp/nginx-limit-req.conf"
        "install/security/nginx_harden.sh|/tmp/nginx-rpc-spam.conf"
        "install/security/caddy_harden.sh|/tmp/caddy_hardened_"
        "install/security/caddy_harden.sh|/tmp/caddy-rpc-spam.conf"
        "install/security/caddy_harden.sh|/tmp/caddy-rate-limit.conf"
        "install/security/consolidated_security.sh|/tmp/snort-selftest.log"
        "install/security/test_security_fixes.sh|/tmp/security_test_file"
        "docs/validate_security_safe.sh|/tmp/security_test_file_"
        "test/ci_test_docs_consistency.sh|/tmp/docs_consistency_match.txt"
    )
    for item in "${checks[@]}"; do
        file="$PROJECT_ROOT/${item%%|*}"
        pattern="${item#*|}"
        if grep -Fq -- "$pattern" "$file"; then
            echo "predictable temp path $pattern still present in $file"
            ok=1
        fi
    done
    for file in         "$PROJECT_ROOT/install/security/nginx_harden.sh"         "$PROJECT_ROOT/install/security/caddy_harden.sh"         "$PROJECT_ROOT/install/security/consolidated_security.sh"         "$PROJECT_ROOT/install/security/test_security_fixes.sh"         "$PROJECT_ROOT/docs/validate_security_safe.sh"         "$PROJECT_ROOT/test/ci_test_docs_consistency.sh"; do
        if ! grep -Fq -- "mktemp" "$file"; then
            echo "$file does not use mktemp"
            ok=1
        fi
    done
    return "$ok"
}

test_monad_install_protects_secrets_and_device() {
    local file="$PROJECT_ROOT/monad_install.sh"
    local ok=0
    if grep -Fq 'MODE=\"0666\"' "$file"; then
        echo "monad_install.sh exposes /dev/triedb world-writable (MODE 0666)"
        ok=1
    fi
    if ! grep -Fq 'OWNER=\"monad\"' "$file" || ! grep -Fq 'GROUP=\"monad\"' "$file"; then
        echo "monad_install.sh udev rule does not restrict device to monad user/group"
        ok=1
    fi
    if ! grep -Fq 'chmod 600 /home/monad/.env' "$file"; then
        echo "monad_install.sh does not chmod .env (keystore password) to 600"
        ok=1
    fi
    if grep -Fq "echo \"Keystore password: \${KEYSTORE_PASS}\" | sudo tee" "$file"; then
        echo "monad_install.sh writes keystore password backup world-readable before chmod"
        ok=1
    fi
    if grep -Eq 'sed .*\$\(openssl rand' "$file"; then
        echo "monad_install.sh passes keystore password in sudo sed argv"
        ok=1
    fi
    if grep -Fq "grep -qv" "$file" || ! grep -Fq "lsblk -no NAME,TYPE" "$file"; then
        echo "monad_install.sh mountpoint guard can fail open on lsblk errors"
        ok=1
    fi
    if grep -Fq '. /home/monad/.env' "$file"; then
        echo "monad_install.sh sources monad-owned .env as root"
        ok=1
    fi
    if ! grep -Fq 'IFS= read -r KEYSTORE_PASSWORD' "$file"; then
        echo "monad_install.sh does not read keystore password from stdin"
        ok=1
    fi
    if ! grep -Fq 'umask 077' "$file"; then
        echo "monad_install.sh does not generate Monad keystores with a private umask"
        ok=1
    fi
    if ! grep -Fq '> /opt/monad/backup/secp-backup' "$file" || ! grep -Fq '> /opt/monad/backup/bls-backup' "$file"; then
        echo "monad_install.sh prints raw Monad IKM output instead of private backup files"
        ok=1
    fi
    if ! grep -Fq 'chmod 600 /home/monad/monad-bft/config/id-secp' "$file" || ! grep -Fq '/home/monad/monad-bft/config/id-bls' "$file"; then
        echo "monad_install.sh does not restrict Monad keystore permissions to 600"
        ok=1
    fi
    if ! grep -Fq 'Refusing to overwrite existing Monad keystores.' "$file"; then
        echo "monad_install.sh can overwrite existing Monad node keys"
        ok=1
    fi
    if grep -Eq 'curl .* -o /home/monad/' "$file"; then
        echo "monad_install.sh downloads directly into monad-owned home (symlink write)"
        ok=1
    fi
    if ! grep -Fq 'mktemp /root/.monad-env.XXXXXX' "$file" || ! grep -Fq 'Refusing to overwrite symlink:' "$file"; then
        echo "monad_install.sh does not download to root mktemp files and refuse symlinks"
        ok=1
    fi
    # shellcheck disable=SC2016  # the literal text is what we search for
    if grep -Fq -- '--password "${KEYSTORE_PASSWORD}"' "$file"; then
        echo "monad_install.sh passes keystore password directly on argv"
        ok=1
    fi
    if ! grep -Fq 'LD_PRELOAD' "$file" || ! grep -Fq '__MONAD_KEYSTORE_PASSWORD__' "$file"; then
        echo "monad_install.sh does not hide keystore password from process argv"
        ok=1
    fi
    if [[ ! -f "$PROJECT_ROOT/install/utils/monad_keystore_argv_guard.c" ]]; then
        echo "monad keystore argv guard source is missing"
        ok=1
    fi
    return "$ok"
}

test_monad_keystore_guard_hides_password() {
    local tmp compiler guard
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    compiler="$(command -v gcc || command -v cc || true)"
    if [[ -z "$compiler" ]]; then
        echo "no C compiler available to build the argv guard"
        return 1
    fi
    guard="$tmp/guard.so"
    "$compiler" -shared -fPIC -O2 -o "$guard" "$PROJECT_ROOT/install/utils/monad_keystore_argv_guard.c" || return 1
    local out
    out="$(LD_PRELOAD="$guard" MONAD_KEYSTORE_PASSWORD='s3cr3t-test' MONAD_KEYSTORE_PASSWORD_MARKER='__MARK__' /bin/echo '__MARK__')"
    [[ "$out" == "s3cr3t-test" ]] || { echo "guard did not substitute placeholder: $out"; return 1; }
    LD_PRELOAD="$guard" MONAD_KEYSTORE_PASSWORD='s3cr3t-test' MONAD_KEYSTORE_PASSWORD_MARKER='__MARK__' \
        /bin/bash -c 'sleep 1; :' '__MARK__' &
    local pid=$!
    sleep 0.3
    local cmdline
    cmdline="$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true)"
    wait "$pid" || true
    if [[ "$cmdline" != *"__MARK__"* || "$cmdline" == *"s3cr3t-test"* ]]; then
        echo "guard leaked password into /proc cmdline: $cmdline"
        return 1
    fi
    return 0
}

test_snort_validates_config_inputs() {
    local file="$PROJECT_ROOT/install/security/consolidated_security.sh"
    local funcs
    funcs="$(sed -n -e '/^is_valid_snort_interface()/,/^}/p' -e '/^is_valid_snort_home_net()/,/^}/p' "$file")"
    if [[ -z "$funcs" ]]; then
        echo "Snort input validators not found in $file"
        return 1
    fi
    # shellcheck disable=SC2016  # literal source text, not an expansion
    if ! grep -Fq 'is_valid_snort_interface "$snort_iface"' "$file" ||
       ! grep -Fq 'is_valid_snort_home_net "$snort_home_net"' "$file"; then
        echo "setup_snort does not validate interface/home_net before use"
        return 1
    fi
    (
        # shellcheck disable=SC1090
        eval "$funcs"
        is_valid_snort_interface eth0 || exit 1
        if is_valid_snort_interface $'eth0\nevil'; then exit 1; fi
        if is_valid_snort_interface 'eth0|e id'; then exit 1; fi
        is_valid_snort_home_net 192.168.0.0/16 || exit 1
        is_valid_snort_home_net 10.0.0.1 || exit 1
        if is_valid_snort_home_net $'10.0.0.0/8"|\ne touch /tmp/pwned\ns|a|b'; then exit 1; fi
        if is_valid_snort_home_net 10.0.0.0/33; then exit 1; fi
        if is_valid_snort_home_net 999.0.0.1/24; then exit 1; fi
    ) || { echo "Snort input validation accepted unsafe values or rejected valid ones"; return 1; }
}

test_configure_quotes_user_values_in_env_file() {
    local tmp marker payload graffiti fake_bin
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    marker="$tmp/injected"
    payload="0x1234567890abcdef1234567890abcdef12345678"
    graffiti="Bob's node'; touch $marker; echo '"
    mkdir -p "$tmp/root/install/utils" "$tmp/root/lib" "$tmp/root/config" "$tmp/bin"
    cp "$PROJECT_ROOT/install/utils/configure.sh" "$tmp/root/install/utils/configure.sh"
    cp "$PROJECT_ROOT/lib/common_functions.sh" "$tmp/root/lib/common_functions.sh"
    fake_bin="$tmp/bin"
    cat > "$fake_bin/whiptail" <<'SH'
#!/bin/bash
mode="" title="" text=""
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
    case "${args[$i]}" in
        --title) title="${args[$((i+1))]}" ;;
        --msgbox|--yesno|--inputbox|--menu)
            mode="${args[$i]}"
            text="${args[$((i+1))]:-}"
            ;;
    esac
done
case "$mode" in
    --msgbox) exit 0 ;;
    --yesno)
        if [[ "$text" == *"Phase 1"* ]]; then exit 1; fi
        exit 0
        ;;
    --menu)
        case "$title" in
            "Network Selection") printf 'mainnet\n' >&2 ;;
            "Hardware Profile") printf 'high\n' >&2 ;;
            "MEV Configuration") printf 'mev-boost\n' >&2 ;;
            *) printf 'mainnet\n' >&2 ;;
        esac
        exit 0
        ;;
    --inputbox)
        case "$title" in
            "Fee Recipient") printf '%s\n' "${MOCK_FEE:-0x0}" >&2 ;;
            "Graffiti") printf '%s\n' "${MOCK_GRAFFITI:-test}" >&2 ;;
        esac
        exit 0
        ;;
esac
exit 0
SH
    chmod +x "$fake_bin/whiptail"
    if ! TERM=xterm PATH="$fake_bin:$PATH" FEE_RECIPIENT="$payload" MOCK_GRAFFITI="$graffiti" \
        script -qec "bash '$tmp/root/install/utils/configure.sh' --interactive" /dev/null >"$tmp/run.log" 2>&1; then
        echo "configure.sh interactive run failed:"
        cat "$tmp/run.log"
        return 1
    fi
    if [[ ! -f "$tmp/root/config/user_config.env" ]]; then
        echo "configure.sh did not write user_config.env"
        cat "$tmp/run.log"
        return 1
    fi
    (
        # shellcheck source=/dev/null
        source "$tmp/root/config/user_config.env"
        [[ "$FEE_RECIPIENT" == "$payload" ]]
        [[ "$GRAFITTI" == "$graffiti" ]]
    ) || { echo "config values did not round-trip; generated:"; cat "$tmp/root/config/user_config.env"; return 1; }
    if [[ -e "$marker" ]]; then
        echo "sourcing user_config.env executed injected shell command"
        return 1
    fi
}

test_installers_use_validated_extract_archive() {
    local file ok=0
    for file in \
        install/consensus/lighthouse.sh \
        install/execution/erigon.sh \
        install/execution/reth.sh \
        install/mev/install_mev_boost.sh \
        install/mev/install_commit_boost.sh; do
        if grep -Eq '^[[:space:]]*tar -x' "$PROJECT_ROOT/$file"; then
            echo "$file extracts archives with raw tar instead of extract_archive"
            ok=1
        fi
        if ! grep -Fq 'extract_archive ' "$PROJECT_ROOT/$file"; then
            echo "$file does not call extract_archive"
            ok=1
        fi
    done
    return "$ok"
}

test_ensure_jwt_secret_rejects_malformed_and_replaces_empty() {
    local tmp jwt_dir jwt_file
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    jwt_dir="$tmp/secrets"
    jwt_file="$jwt_dir/jwt.hex"
    mkdir -p "$jwt_dir"
    : > "$jwt_file"
    ensure_jwt_secret "$jwt_file" >/dev/null || return 1
    [[ "$(wc -c < "$jwt_file")" -eq 65 ]] || return 1
    grep -Eq '^[0-9a-fA-F]{64}$' "$jwt_file" || return 1
    printf 'short-secret\n' > "$jwt_file"
    if ensure_jwt_secret "$jwt_file" >/dev/null 2>&1; then
        echo "ensure_jwt_secret accepted malformed JWT secret"
        return 1
    fi
    [[ "$(cat "$jwt_file")" == "short-secret" ]]
}

test_ensure_jwt_secret_accepts_0x_prefixed_secret() {
    local tmp jwt_file secret
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    jwt_file="$tmp/secrets/jwt.hex"
    mkdir -p "$tmp/secrets"
    # Format written by `prysm.sh beacon-chain generate-auth-secret` and geth.
    secret="0x0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    printf '%s' "$secret" > "$jwt_file"
    if ! ensure_jwt_secret "$jwt_file" >/dev/null 2>&1; then
        echo "ensure_jwt_secret rejected a 0x-prefixed JWT secret"
        return 1
    fi
    [[ "$(cat "$jwt_file")" == "$secret" ]] || return 1
    printf '0x%s' "abc" > "$jwt_file"
    if ensure_jwt_secret "$jwt_file" >/dev/null 2>&1; then
        echo "ensure_jwt_secret accepted a short 0x-prefixed JWT secret"
        return 1
    fi
    # Reth, Lighthouse and Lodestar strip only a lowercase 0x, so 0X must be refused here
    printf '0X%s' "${secret#0x}" > "$jwt_file"
    if ensure_jwt_secret "$jwt_file" >/dev/null 2>&1; then
        echo "ensure_jwt_secret accepted an uppercase 0X JWT secret"
        return 1
    fi
}

test_ensure_secret_env_var_private_idempotent_unlogged() {
    local tmp env_file first second value output
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' RETURN
    env_file="$tmp/secrets/commit-boost-signer.env"

    output="$(ensure_secret_env_var "$env_file" CB_SIGNER_ADMIN_JWT 2>&1)" || return 1
    [[ -f "$env_file" ]] || return 1
    [[ "$(stat -c '%a' "$env_file")" == "600" ]] || return 1
    [[ "$(stat -c '%a' "$(dirname "$env_file")")" == "700" ]] || return 1
    grep -Eq '^CB_SIGNER_ADMIN_JWT=[0-9a-f]{64}$' "$env_file" || return 1
    first="$(cat "$env_file")"
    value="${first#CB_SIGNER_ADMIN_JWT=}"
    [[ "$output" != *"$value"* ]] || { echo "secret value was logged"; return 1; }

    output="$(ensure_secret_env_var "$env_file" CB_SIGNER_ADMIN_JWT 2>&1)" || return 1
    second="$(cat "$env_file")"
    [[ "$first" == "$second" ]] || { echo "secret changed on rerun"; return 1; }
    [[ "$output" != *"$value"* ]] || { echo "secret value was logged on rerun"; return 1; }

    printf 'CB_SIGNER_ADMIN_JWT=\n' > "$env_file"
    ensure_secret_env_var "$env_file" CB_SIGNER_ADMIN_JWT >/dev/null 2>&1 || return 1
    grep -Eq '^CB_SIGNER_ADMIN_JWT=[0-9a-f]{64}$' "$env_file" || return 1
    [[ "$(stat -c '%a' "$env_file")" == "600" ]]
}

echo "=========================================="
echo "Security Hardening Test Suite"
echo "=========================================="

run_test "extract_archive rejects tar path traversal" test_extract_archive_rejects_tar_path_traversal
run_test "installers use validated extract_archive" test_installers_use_validated_extract_archive
run_test "extract_archive rejects zip path traversal" test_extract_archive_rejects_zip_path_traversal
run_test "extract_archive rejects zip symlink escape (relative and absolute)" test_extract_archive_rejects_zip_symlink_escape_relative_and_absolute
run_test "extract_archive rejects chained zip symlink escape" test_extract_archive_rejects_zip_chained_symlink_escape
run_test "extract_archive allows safe zip symlink" test_extract_archive_allows_safe_zip_symlink
run_test "extract_archive rejects strip-components symlink escape" test_extract_archive_rejects_strip_components_symlink_escape
run_test "extract_archive rejects chains of symlinks escaping destination" test_extract_archive_rejects_chained_symlink_escape
run_test "extract_archive rejects stripped hardlink traversal" test_extract_archive_rejects_stripped_hardlink_traversal
run_test "extract_archive still extracts safe zip archives" test_extract_archive_still_extracts_safe_archives
run_test "extract_archive accepts zip relative symlink inside root" test_extract_archive_accepts_zip_relative_symlink
run_test "extract_archive rejects zip symlink escaping destination" test_extract_archive_rejects_zip_symlink_escape
run_test "extract_archive rejects zip member written through escaping symlink" test_extract_archive_rejects_zip_write_through_symlink
run_test "ensure_jwt_secret hardens existing JWT permissions" test_ensure_jwt_secret_hardens_existing_permissions
run_test "ensure_jwt_secret creates private JWT secret" test_ensure_jwt_secret_creates_private_secret
run_test "ensure_jwt_secret rejects symlink JWT path" test_ensure_jwt_secret_rejects_symlink
run_test "ensure_jwt_secret rejects malformed and replaces empty" test_ensure_jwt_secret_rejects_malformed_and_replaces_empty
run_test "ensure_jwt_secret accepts 0x-prefixed secret (prysm/geth format)" test_ensure_jwt_secret_accepts_0x_prefixed_secret
run_test "ensure_secret_env_var is private, idempotent, and never logs the value" test_ensure_secret_env_var_private_idempotent_unlogged
run_test "github_latest_release_json keeps auth token out of curl argv" test_github_latest_release_keeps_token_out_of_argv
run_test "TCP port probe treats host/port as data" test_tcp_port_probe_does_not_eval_host
run_test "privileged scripts avoid predictable /tmp paths" test_privileged_scripts_avoid_predictable_tmp_paths
run_test "monad_install protects .env, password backup, and triedb device" test_monad_install_protects_secrets_and_device
run_test "monad keystore argv guard hides password from cmdline" test_monad_keystore_guard_hides_password
run_test "setup_snort validates interface and HOME_NET inputs" test_snort_validates_config_inputs
run_test "configure.sh shell-quotes user values in user_config.env" test_configure_quotes_user_values_in_env_file

test_test_suite_has_no_duplicate_function_names() {
    local script="$SCRIPT_DIR/test_security_hardening.sh"
    local dups
    dups="$(grep -oE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$script" | sort | uniq -d)"
    if [[ -n "$dups" ]]; then
        echo "duplicate test function names: $dups"
        return 1
    fi
}

run_test "security test suite has no duplicate function names" test_test_suite_has_no_duplicate_function_names

print_summary
