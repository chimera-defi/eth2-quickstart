#!/bin/bash
# Validates that Nginx and Caddy configs are rendered from shared proxy policy.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT" || exit 1

# shellcheck source=../exports.sh
source "$PROJECT_ROOT/exports.sh"
# shellcheck source=../lib/common_functions.sh
source "$PROJECT_ROOT/lib/common_functions.sh"
# shellcheck source=../install/web/nginx_helpers.sh
source "$PROJECT_ROOT/install/web/nginx_helpers.sh"
# shellcheck source=../install/web/caddy_helpers.sh
source "$PROJECT_ROOT/install/web/caddy_helpers.sh"

tmp_nginx="$(mktemp)"
tmp_caddy="$(mktemp)"
trap 'rm -f "$tmp_nginx" "$tmp_caddy"' EXIT

export CI_E2E=true

create_nginx_config "${SERVER_NAME:-rpc.sharedtools.org}" "$tmp_nginx" "false"
create_caddy_config_auto_https "${SERVER_NAME:-rpc.sharedtools.org}" "$tmp_caddy"

# Regression: SSL site config must not contain literal "\n" (broke nginx -t on master)
tmp_ssl="$(mktemp)"
create_nginx_config "${SERVER_NAME:-rpc.sharedtools.org}" "$tmp_ssl" "true" /tmp/c.pem /tmp/k.pem
if grep -q '\\n' "$tmp_ssl"; then
    printf "%s\n" "FAIL: SSL nginx config contains a literal backslash-n" >&2
    rm -f "$tmp_ssl"
    exit 1
fi
# shellcheck disable=SC2016  # literal nginx variables, not shell expansion
if ! grep -q 'return 301 https://$server_name$request_uri;' "$tmp_ssl"; then
    echo "FAIL: HTTPS redirect target malformed" >&2
    rm -f "$tmp_ssl"
    exit 1
fi
rm -f "$tmp_ssl"

assert_contains() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    if grep -Eq "$pattern" "$file"; then
        echo "✓ $label"
    else
        echo "✗ Missing: $label"
        echo "  pattern: $pattern"
        echo "  file: $file"
        exit 1
    fi
}

assert_contains "$tmp_nginx" 'location \^~ /rpc' "nginx rpc route"
assert_contains "$tmp_caddy" '@rpc_path path /rpc\*' "caddy rpc route"
assert_contains "$tmp_nginx" 'location \^~ /ws' "nginx ws route"
assert_contains "$tmp_caddy" '@ws_path path /ws\*' "caddy ws route"

assert_contains "$tmp_nginx" "if \\(\\\$request_method != POST\\)" "nginx rpc method restriction"
assert_contains "$tmp_caddy" '@rpc_post method POST' "caddy rpc method restriction"
assert_contains "$tmp_nginx" 'upstream rpc_backend' "nginx rpc upstream block"
assert_contains "$tmp_nginx" 'upstream ws_backend' "nginx ws upstream block"
assert_contains "$tmp_nginx" 'proxy_cache rpc_read_cache' "nginx rpc cache directive"
assert_contains "$tmp_nginx" 'proxy_cache_background_update on;' "nginx cache background update"
assert_contains "$tmp_nginx" 'proxy_cache_revalidate on;' "nginx cache revalidate"
assert_contains "$tmp_nginx" 'gzip on;' "nginx response compression"
assert_contains "$tmp_nginx" 'proxy_next_upstream error timeout http_500 http_502 http_503 http_504;' "nginx upstream retry policy"
assert_contains "$tmp_caddy" 'lb_policy least_conn' "caddy load balancing policy"
assert_contains "$tmp_caddy" 'lb_try_duration 5s' "caddy retry duration"
assert_contains "$tmp_caddy" 'encode zstd gzip' "caddy response compression"
assert_contains "$tmp_nginx" 'm3u8\|m3u\|php' "nginx spam path block list"
assert_contains "$tmp_caddy" 'm3u8\|m3u\|php' "caddy spam path block list"

echo "Server name validation"
valid_caddy="$(mktemp)"
guard_nginx="$(mktemp)"
guard_caddy="$(mktemp)"
trap 'rm -f "$tmp_nginx" "$tmp_caddy" "$valid_caddy" "$guard_nginx" "$guard_caddy"' EXIT

# Valid hostnames and single-label names still render.
render_nginx_site_config "rpc.sharedtools.org" "$valid_caddy" "false"
render_nginx_site_config "localhost" "$valid_caddy" "false"
render_caddy_site_config "rpc.sharedtools.org" "$valid_caddy" "auto"
render_caddy_site_config "localhost" "$valid_caddy" "auto"
echo "✓ valid server names render"

bad_names=(
    'evil.example; include /etc/passwd'
    $'evil.example\n}'
    $'evil.example\n    location / { return 200; } #'
    'bad..example.com'
    '-bad.example.com'
    'bad-.example.com'
    'bad name.example'
    'bad_name.example'
    "$(printf 'a%.0s' {1..64}).example.com"
)
for bad in "${bad_names[@]}"; do
    printf 'sentinel\n' > "$guard_nginx"
    if render_nginx_site_config "$bad" "$guard_nginx" "false" 2>/dev/null; then
        echo "✗ nginx accepted invalid server name: $bad" >&2
        exit 1
    fi
    if ! grep -qx 'sentinel' "$guard_nginx"; then
        echo "✗ nginx overwrote config on invalid server name: $bad" >&2
        exit 1
    fi

    printf 'sentinel\n' > "$guard_caddy"
    if render_caddy_site_config "$bad" "$guard_caddy" "auto" 2>/dev/null; then
        echo "✗ caddy accepted invalid server name: $bad" >&2
        exit 1
    fi
    if ! grep -qx 'sentinel' "$guard_caddy"; then
        echo "✗ caddy overwrote config on invalid server name: $bad" >&2
        exit 1
    fi
done
echo "✓ invalid server names rejected without touching existing config"

echo "✓ Shared proxy policy rendering looks consistent"
