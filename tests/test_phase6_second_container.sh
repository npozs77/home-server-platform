#!/usr/bin/env bash
# CI_SAFE=true
# Test: the helper's command and routes options, and what validate says about them
# Usage: bash tests/test_phase6_second_container.sh

set -uo pipefail

PASSED=0; FAILED=0
check() {
    local desc="$1"; shift
    if "$@"; then PASSED=$((PASSED + 1)); echo "✓ PASS: $desc"; else FAILED=$((FAILED + 1)); echo "✗ FAIL: $desc"; fi
}

if ! command -v yq >/dev/null; then echo "SKIP: yq not installed"; exit 0; fi

TMP_DIR=$(mktemp -d); trap 'rm -rf "$TMP_DIR"' EXIT
SCRIPT_DIR="scripts/docker-helper"
DATA_BASE="${TMP_DIR}/data"; COMPOSE_DIR="${TMP_DIR}/live"; SERVICES_CONFIG="${TMP_DIR}/services.yml"
CADDYFILE="${TMP_DIR}/Caddyfile"; INTERNAL_SUBDOMAIN=home.test; SERVER_IP=192.0.2.1
_SO_ERR_VALIDATION=1; _SO_ERR_CONFLICT=1; _SO_ERR_GENERAL=1

print_info() { :; }; print_header() { :; }
print_success() { echo "✓ $1"; }; print_error() { echo "✗ $1"; }
HEALTH=healthy
docker() {
    case "$*" in
        *"if .State.Health"*) [[ -z "$HEALTH" ]] || echo yes ;;
        *State.Health.Status*) echo "$HEALTH" ;;
        *State.Running*) echo true ;;
    esac
}
dig() { :; }; curl() { :; }

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/compose-gen.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/service-ops.sh"
set +e
_so_log() { :; }
apply_caddyfile() { :; }

# define <yaml of web's extra lines> [<yaml of side's extra lines>]
define() {
    printf 'services:\n  web:\n    image: x/app:1\n    port: 8080\n%b  side:\n    image: x/app:1\n    no_proxy: true\n%b' "$1" "${2:-}" >"$SERVICES_CONFIG"
}
route() { printf '    routes:\n      - { path: "%s", service: "%s", port: %s }\n' "$@"; }
valid() { validate_service_definition "$1" >/dev/null; }
invalid() { ! valid "$1"; }
block() { : >"$CADDYFILE"; add_caddy_entry web web 8080 >/dev/null; cat "$CADDYFILE"; }
has() { [[ "$1" == *"$2"* ]]; }
lacks() { ! has "$@"; }
generated() { generate_compose_file "$1" "$SERVICES_CONFIG" "$COMPOSE_DIR" "$DATA_BASE" UTC true; }
line() { validate_service "$1" | grep -F "$2"; }

echo "command"
define "" '    command: [serve-side, --level=2]\n'
check "a list of plain words passes" valid side
check "is written as given" has "$(generated side)" 'command: ["serve-side","--level=2"]'
check "a second container publishes no port" lacks "$(generated side)" "ports:"
check "no command, no line" lacks "$(generated web)" "command:"
define "" '    command: serve-side\n'
check "a string is refused" invalid side
define "" '    command: ["${SECRET}"]\n'
check "a variable is refused" invalid side
define "" '    command: ["a b"]\n'
check "a word with a space is refused" invalid side

echo "routes"
define ""
plain="$(block)"
check "without routes the block proxies to the service" has "$plain" "    reverse_proxy web:8080"
check "without routes there are no handle blocks" lacks "$plain" "handle /"
define "$(route /api/ side 9000)\n"
check "a route passes" valid web
routed="$(block)"
check "the path goes to the other service" has "$routed" $'    handle /api/* {\n        reverse_proxy side:9000\n    }'
check "the rest goes to this one" has "$routed" $'    handle {\n        reverse_proxy web:8080\n    }'
check "the path is not stripped" lacks "$routed" "handle_path"
check "no placeholder is left" lacks "$routed" "{{"
check "no quote mark is written" lacks "$routed$plain" '"'
for bad in api /api "/" "/a b/" '/x/ {' "/../" "/A/"; do
    define "$(route "$bad" side 9000)\n"
    check "path '${bad}' is refused" invalid web
done
define "$(route /api/ nowhere 9000)\n"
check "a route to an undefined service is refused" invalid web
define "$(route /api/ web 9000)\n"
check "a route to itself is refused" invalid web
for bad in 0 65536 '"9000 x"'; do
    define "$(route /api/ side "$bad")\n"
    check "port ${bad} is refused" invalid web
done
define '    routes:\n      - { path: /a/, service: side, port: 1, extra: x }\n'
check "an unknown key is refused" invalid web
define '    routes:\n      - { path: /a/, service: side, port: 1 }\n      - { path: /a/, service: side, port: 2 }\n'
check "a path used twice is refused" invalid web
define "" '    routes:\n      - { path: /a/, service: web, port: 1 }\n'
check "routes without a host name are refused" invalid side

echo "validate"
define "$(route /api/ side 9000)\n"
block >/dev/null
check "a current route passes" has "$(line web routes)" "✓ Caddy routes"
define "$(route /api/ side 9001)\n"
check "a changed route fails" has "$(line web routes)" "✗ Caddy routes"
define ""
block >/dev/null
define "$(route /api/ side 9000)\n"
check "a missing route fails" has "$(line web routes)" "✗ Caddy routes"
block >/dev/null
define ""
check "a route removed from the definition but still served fails" has "$(line web routes)" "✗ Caddy routes"
define "$(route /api/ side 9000)\n"
check "a healthy container without a host name passes" has "$(line side healthy)" "✓ Container reports healthy"
HEALTH=unhealthy
check "an unhealthy one fails" has "$(line side healthy)" "✗ Container reports healthy"
HEALTH=""
check "no health check, no line" test -z "$(line side healthy)"
HEALTH=unhealthy
check "a service with a host name is judged by HTTPS, not this" test -z "$(line web healthy)"

echo "Passed: ${PASSED}  Failed: ${FAILED}"
[[ $FAILED -eq 0 ]]
