#!/usr/bin/env bash
# CI_SAFE=true
# Test: the security governance check fails on unrecorded risky grants
# Usage: bash tests/test_security_checks.sh

set -uo pipefail

PASSED=0; FAILED=0
check() {
    local desc="$1"; shift
    if "$@"; then PASSED=$((PASSED + 1)); echo "✓ PASS: $desc"; else FAILED=$((FAILED + 1)); echo "✗ FAIL: $desc"; fi
}

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="${REPO_ROOT}/scripts/operations/check-security.sh"
TMP_DIR=$(mktemp -d); trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "${TMP_DIR}/scripts" "${TMP_DIR}/configs"

passes() { bash "$CHECK" "$TMP_DIR" >/dev/null 2>&1; }
fails() { ! passes; }
with() { printf '%s\n' "$1" > "${TMP_DIR}/scripts/a.sh"; }

# Split words so this file holds no risky grant itself
CH="ch""mod"; SOCK="/var/run/docker.so""ck"
for bad in "$CH 777 /x" "$CH -R 0777 /x" "$CH 666 /x" "$CH o+w /x" "$CH a+rwx /x" "mkdir -m 777 /x" \
           "echo 'u ALL=(ALL) NOPASS""WD: ALL'" 'usermod -aG docker "$U"' "adduser bob docker" 'gpasswd -a "$U" docker' \
           "-v ${SOCK}:${SOCK}:ro" "docker run --privi""leged x"; do
    with "$bad"; check "fails on: $bad" fails
done
for good in "$CH 755 /x" "$CH 2775 /x" "$CH 600 /x" "$CH o-w /x" "$CH +x /x" "# $CH 777 is not allowed" \
            'usermod -aG family "$U"' "docker ps" 'gpasswd -d "$U" docker'; do
    with "$good"; check "passes: $good" passes
done

with "$CH 777 /x"
echo "world-writable|scripts/a.sh|$CH 777 /x|accepted for the test" > "${TMP_DIR}/configs/security-exceptions.conf"
check "a recorded exception passes" passes
echo "world-writable|scripts/a.sh|$CH 777 /x|" > "${TMP_DIR}/configs/security-exceptions.conf"
check "an exception without a reason fails" fails
echo "world-writable|scripts/a.sh|$CH 777 /x|accepted" > "${TMP_DIR}/configs/security-exceptions.conf"
with "true"
check "a stale exception fails" fails

check "this repository passes" bash "$CHECK" "$REPO_ROOT"

echo "Passed: ${PASSED}  Failed: ${FAILED}"
[[ "$FAILED" -eq 0 ]]
