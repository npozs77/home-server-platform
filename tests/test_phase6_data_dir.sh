#!/usr/bin/env bash
# CI_SAFE=true
# Test: the helper never creates a world-writable data folder
# Usage: bash tests/test_phase6_data_dir.sh

set -uo pipefail

PASSED=0; FAILED=0
check() {
    local desc="$1"; shift
    if "$@"; then PASSED=$((PASSED + 1)); echo "✓ PASS: $desc"; else FAILED=$((FAILED + 1)); echo "✗ FAIL: $desc"; fi
}

if ! command -v yq >/dev/null; then echo "SKIP: yq not installed"; exit 0; fi

TMP_DIR=$(mktemp -d); trap 'rm -rf "$TMP_DIR"' EXIT
SCRIPT_DIR="scripts/docker-helper"
DATA_BASE="${TMP_DIR}/data"; COMPOSE_DIR="$TMP_DIR"; SERVICES_CONFIG="${TMP_DIR}/services.yml"
CHOWNS="${TMP_DIR}/chowns"

cat > "$SERVICES_CONFIG" <<YML
services:
  plain:
    volumes:
      - ${DATA_BASE}/plain/sub:/sub
  owned:
    run_as: "1000:1000"
  kept: {}
YML

print_info() { :; }; print_success() { :; }; print_error() { :; }; print_header() { :; }
chown() { echo "$*" >> "$CHOWNS"; }

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib/service-ops.sh"
set +e

mode() { ls -ld "$1" | cut -c1-10; }
is_mode() { [[ "$(mode "$1")" == "$2" ]]; }
not_world_writable() { [[ -z "$(find "$1" -perm -002)" ]]; }

# A permissive umask shows the modes come from the helper, not the caller
umask 000

create_data_directory plain >/dev/null
check "no run_as: data folder is 755" is_mode "${DATA_BASE}/plain" drwxr-xr-x
check "no run_as: nothing under it is world-writable" not_world_writable "${DATA_BASE}/plain"

create_data_directory owned >/dev/null
check "run_as: ownership goes to run_as" grep -q "^-R 1000:1000 ${DATA_BASE}/owned\$" "$CHOWNS"
check "run_as: data folder is not world-writable" not_world_writable "${DATA_BASE}/owned"

mkdir -p "${DATA_BASE}/kept"; chmod 775 "${DATA_BASE}/kept"
create_data_directory kept >/dev/null
check "an existing folder keeps its mode" is_mode "${DATA_BASE}/kept" drwxrwxr-x

create_data_directory dry true >/dev/null
check "dry run creates nothing" test ! -e "${DATA_BASE}/dry"

echo "Passed: ${PASSED}  Failed: ${FAILED}"
[[ "$FAILED" -eq 0 ]]
