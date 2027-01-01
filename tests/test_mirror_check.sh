#!/usr/bin/env bash
# CI_SAFE=true
# Test: the mirror privacy check sees uncommitted and untracked files
# Usage: bash tests/test_mirror_check.sh

set -uo pipefail

PASSED=0; FAILED=0
check() {
    local desc="$1"; shift
    if "$@"; then PASSED=$((PASSED + 1)); echo "✓ PASS: $desc"; else FAILED=$((FAILED + 1)); echo "✗ FAIL: $desc"; fi
}

if ! git filter-repo --version >/dev/null 2>&1; then echo "SKIP: git-filter-repo not installed"; exit 0; fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR=$(mktemp -d); trap 'rm -rf "$TMP_DIR"' EXIT
REPO="${TMP_DIR}/repo"
# Split so this file does not itself trip the check
MARK="ff""-tool"

mkdir -p "${REPO}/scripts/operations" "${REPO}/.github" "${REPO}/private"
cp "${REPO_ROOT}/scripts/operations/check-mirror-privacy.sh" "${REPO}/scripts/operations/"
# The script matches two of its own lines; redact only those, as the real rules do
printf '%s\n' "'*${MARK}*'==>'*private*'" "npozs77/fam""ily==>private-repo" > "${REPO}/.github/mirror-redactions.txt"
echo "public text" > "${REPO}/readme.md"
g() { git -C "$REPO" -c user.name=t -c user.email=t@localhost "$@"; }
g init -q -b main && g add -A && g commit -q --no-verify --no-gpg-sign -m init

passes() { bash "${REPO}/scripts/operations/check-mirror-privacy.sh" >/dev/null 2>&1; }
leaks() { ! passes; }
restore() { g reset -q --hard && g clean -qfd; }

check "clean repository passes" passes

echo "$MARK" >> "${REPO}/readme.md"
check "unstaged change is caught" leaks
g add readme.md
check "staged change is caught" leaks
restore

echo "$MARK" > "${REPO}/new file.md"
check "untracked file is caught" leaks
restore

mkdir -p "${REPO}/private"; echo "$MARK" > "${REPO}/private/note.md"
check "untracked file under private/ is allowed" passes
check "the repository is left as it was" test "$(g rev-list --count HEAD)" = 1
restore

rm "${REPO}/readme.md"
check "deleted file does not break the check" passes

echo "Passed: ${PASSED}  Failed: ${FAILED}"
[[ "$FAILED" -eq 0 ]]
