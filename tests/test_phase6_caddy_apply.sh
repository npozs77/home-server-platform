#!/usr/bin/env bash
# CI_SAFE=true
# Test: Caddyfile changes reach the running Caddy, and validate accepts redirects
# The single-file bind mount is modelled with a hard link: a write that replaces
# the Caddyfile (sed -i, mv) leaves the fake container on the old content.
# Usage: bash tests/test_phase6_caddy_apply.sh

set -uo pipefail

PASSED=0; FAILED=0
check() {
    local desc="$1"; shift
    if "$@"; then PASSED=$((PASSED + 1)); else FAILED=$((FAILED + 1)); echo "✗ FAIL: $desc"; fi
}

TMP_DIR=$(mktemp -d); trap 'rm -rf "$TMP_DIR"' EXIT
CADDYFILE="${TMP_DIR}/Caddyfile"
MOUNT="${TMP_DIR}/mounted"       # what the container sees
SERVED="${TMP_DIR}/served"       # what Caddy has loaded
CALLS="${TMP_DIR}/calls"

SCRIPT_DIR="scripts/docker-helper"
INTERNAL_SUBDOMAIN="home.example.com"
SERVER_IP="192.0.2.1"
DATA_BASE="$TMP_DIR"; COMPOSE_DIR="$TMP_DIR"; SERVICES_CONFIG="${TMP_DIR}/services.yml"

print_info() { :; }; print_success() { :; }; print_error() { :; }; print_header() { :; }
sleep() { :; }
BROKEN_MOUNT=false   # true: a restart does not refresh the container's file
docker() {
    case "$*" in
        "exec caddy cat "*)               cat "$MOUNT" ;;
        "exec -i caddy caddy validate "*) ! grep -q INVALID ;;
        "exec caddy caddy reload "*)      echo reload >> "$CALLS"; cp "$MOUNT" "$SERVED" ;;
        "restart caddy")
            echo restart >> "$CALLS"
            [[ "$BROKEN_MOUNT" == "true" ]] || { ln -f "$CADDYFILE" "$MOUNT"; cp "$MOUNT" "$SERVED"; } ;;
        "inspect "*)                      echo true ;;
    esac
}

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/service-ops.sh"
set +e

block() { printf '# BEGIN helper:%s\n%s.example {\n}\n# END helper:%s\n' "$1" "$1" "$1"; }
reset() {
    { block foo; block foo-bar; } > "$CADDYFILE"
    rm -f "$MOUNT" "$CALLS"; ln "$CADDYFILE" "$MOUNT"; cp "$CADDYFILE" "$SERVED"
    BROKEN_MOUNT=false
}
make_stale() { rm -f "$MOUNT"; echo "old" > "$MOUNT"; cp "$MOUNT" "$SERVED"; }
inode() { ls -i "$1" | awk '{print $1}'; }
served_current() { cmp -s "$SERVED" "$CADDYFILE"; }
restarted() { grep -q restart "$CALLS" 2>/dev/null; }
has() { grep -q "^# BEGIN helper:${1}\$" "$CADDYFILE"; }
lacks() { ! has "$1"; }

# remove: in place, exact service only
reset; before=$(inode "$CADDYFILE")
remove_caddy_entry foo >/dev/null
check "remove keeps the inode" test "$(inode "$CADDYFILE")" = "$before"
check "remove deletes the block" lacks foo
check "remove foo keeps foo-bar" has foo-bar
check "remove is served without a restart" served_current
check "in-sync Caddy is not restarted" eval '! restarted'

# add
reset; add_caddy_entry new new 80 >/dev/null
check "add is served" served_current
check "add does not restart an in-sync Caddy" eval '! restarted'

reset; { block foo-bar; } > "$CADDYFILE"
add_caddy_entry foo foo 80 >/dev/null
check "add foo is not skipped because foo-bar exists" has foo

# stale container
reset; make_stale
add_caddy_entry new new 80 >/dev/null
check "stale Caddy is restarted on add" restarted
check "stale Caddy serves the new file afterwards" served_current

reset; make_stale
add_caddy_entry foo foo 80 >/dev/null
check "add with an existing entry repairs a stale Caddy" served_current

# failures
reset; make_stale; BROKEN_MOUNT=true; cp "$CADDYFILE" "${TMP_DIR}/orig"
add_caddy_entry new new 80 >/dev/null; rc=$?
check "add fails when Caddy stays stale" test "$rc" -ne 0
check "failed add restores the Caddyfile" cmp -s "$CADDYFILE" "${TMP_DIR}/orig"

reset; make_stale; echo INVALID >> "$CADDYFILE"; cp "$CADDYFILE" "${TMP_DIR}/orig"
add_caddy_entry new new 80 >/dev/null; rc=$?
check "add fails on an invalid Caddyfile" test "$rc" -ne 0
check "an invalid Caddyfile never restarts Caddy" eval '! restarted'
check "invalid add restores the Caddyfile" cmp -s "$CADDYFILE" "${TMP_DIR}/orig"

reset; grep -v '^# END helper:foo$' "$CADDYFILE" > "${TMP_DIR}/orig"; cp "${TMP_DIR}/orig" "$CADDYFILE"
remove_caddy_entry foo >/dev/null; rc=$?
check "remove fails without an END marker" test "$rc" -ne 0
check "remove without an END marker changes nothing" cmp -s "$CADDYFILE" "${TMP_DIR}/orig"

# validate: redirect codes, and a stale Caddy is reported
yq() { case "$*" in *no_proxy*) echo false ;; *) echo foo ;; esac; }
dig() { echo "$SERVER_IP"; }
curl() { echo "$HTTP_CODE"; }
mkdir -p "${TMP_DIR}/foo"; : > "${TMP_DIR}/foo/docker-compose.yml"
# shellcheck source=/dev/null
source scripts/operations/utils/validation-docker-helper-utils.sh
set +e

reset
for HTTP_CODE in 200 301 302 303 307 308; do
    check "validate accepts ${HTTP_CODE}" eval 'validate_service foo >/dev/null'
    check "deploy check accepts ${HTTP_CODE}" validate_https_accessible
done
for HTTP_CODE in 304 404 502; do
    check "validate rejects ${HTTP_CODE}" eval '! validate_service foo >/dev/null'
    check "deploy check rejects ${HTTP_CODE}" eval '! validate_https_accessible'
done
HTTP_CODE=200; make_stale; rm -f "$CALLS"
check "validate fails on a stale Caddy" eval '! validate_service foo >/dev/null'
check "validate never restarts Caddy" eval '! restarted'

echo "Caddy apply: ${PASSED} passed, ${FAILED} failed"
[[ $FAILED -eq 0 ]]
