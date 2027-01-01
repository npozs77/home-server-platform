#!/usr/bin/env bash
# CI_SAFE=true
# Test: the helper's render and apply, and the harden option
# Usage: bash tests/test_phase6_deploy_ops.sh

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
CALLS="${TMP_DIR}/calls"
CADDYFILE="${TMP_DIR}/Caddyfile"
mkdir -p "${TMP_DIR}/out" "$COMPOSE_DIR"

cat > "$SERVICES_CONFIG" <<YML
services:
  plain:
    image: ghcr.io/x/app:1.0.0
    port: 8080
  hard:
    image: ghcr.io/x/app:1.0.0
    port: 8080
    harden: true
YML

print_info() { :; }; print_success() { :; }; print_error() { :; }; print_header() { :; }
docker() { echo "docker $*" >> "$CALLS"; [[ "$*" == *"--format json"* ]] && echo '{}'; return 0; }

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/compose-gen.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/service-ops.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/deploy-ops.sh"
set +e

# The parts that reach other containers
_so_log() { :; }
validate_service_definition() { :; }
dns_record_exists() { [[ -f "${TMP_DIR}/has_dns" ]]; }
caddy_entry_exists() { [[ -f "${TMP_DIR}/has_caddy" ]]; }
add_dns_record() { echo "add_dns $1" >> "$CALLS"; }
add_caddy_entry() { echo "add_caddy $1" >> "$CALLS"; }
remove_dns_record() { echo "remove_dns" >> "$CALLS"; }
remove_caddy_entry() { echo "remove_caddy" >> "$CALLS"; }

called() { grep -q -- "$1" "$CALLS"; }
uncalled() { ! grep -q -- "$1" "$CALLS"; }
file_has() { grep -q -- "$2" "$1"; }
file_lacks() { ! grep -q -- "$2" "$1"; }

echo "render"
sed 's/app:1.0.0/app:2.0.0/' "$SERVICES_CONFIG" > "${TMP_DIR}/candidate.yml"
: > "$CALLS"
cmd_render render hard "${TMP_DIR}/out" "${TMP_DIR}/candidate.yml" >/dev/null
RENDERED="${TMP_DIR}/out/hard/docker-compose.yml"
check "uses the given definitions" file_has "$RENDERED" "image: ghcr.io/x/app:2.0.0"
check "harden adds no-new-privileges" file_has "$RENDERED" "no-new-privileges:true"
check "harden drops all capabilities" file_has "$RENDERED" "cap_drop:"
check "writes the resolved form" test -f "${TMP_DIR}/out/config.json"
check "writes nothing live" test ! -e "${COMPOSE_DIR}/hard"
check "starts nothing" uncalled " up "
check "touches no DNS or Caddy" uncalled "^add_\|^remove_"
cmd_render render plain "${TMP_DIR}/out" >/dev/null
check "without harden nothing is added" file_lacks "${TMP_DIR}/out/plain/docker-compose.yml" "security_opt"
cmd_render render plain "${TMP_DIR}/nowhere" >/dev/null 2>&1
check "render needs an existing folder" test "$?" -ne 0

echo "apply"
: > "$CALLS"
cmd_apply apply hard "$RENDERED" >/dev/null
check "installs the file it was given" cmp -s "$RENDERED" "${COMPOSE_DIR}/hard/docker-compose.yml"
check "recreates the service" called "compose -f ${COMPOSE_DIR}/hard/docker-compose.yml up -d --force-recreate"
check "adds a missing DNS record" called "^add_dns hard"
check "adds a missing Caddy entry" called "^add_caddy hard"
check "removes no DNS or Caddy entry" uncalled "^remove_"
touch "${TMP_DIR}/has_dns" "${TMP_DIR}/has_caddy"
: > "$CALLS"
cmd_apply apply hard "$RENDERED" >/dev/null
check "existing entries are left alone" uncalled "^add_\|^remove_"

echo "validate"
print_success() { echo "✓ $1"; }; print_error() { echo "✗ $1"; }
dig() { :; }; curl() { :; }
INTERNAL_SUBDOMAIN=home.test; SERVER_IP=192.0.2.1
# hardening <service> <what docker inspect answers> — the line validate prints for it
hardening() {
    local answer="$2"
    docker() { case "$*" in *SecurityOpt*) echo "$answer" ;; *) echo true ;; esac; }
    validate_service "$1" | grep 'Hardened'
}
is_line() { [[ "$(hardening hard "$2")" == "$1 Hardened: no-new-privileges, all capabilities dropped" ]]; }

check "a hardened container passes" is_line ✓ "[no-new-privileges:true] [ALL]"
check "other security options do not matter" is_line ✓ "[apparmor=x no-new-privileges:true] [ALL]"
check "no settings at all fails" is_line ✗ "[] []"
check "missing no-new-privileges fails" is_line ✗ "[] [ALL]"
check "no-new-privileges:false fails" is_line ✗ "[no-new-privileges:false] [ALL]"
check "only some capabilities dropped fails" is_line ✗ "[no-new-privileges:true] [NET_RAW]"
check "a missing container fails" is_line ✗ ""
check "no line without harden" test -z "$(hardening plain "[] []")"

echo "Passed: ${PASSED}  Failed: ${FAILED}"
[[ $FAILED -eq 0 ]]
