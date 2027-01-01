#!/usr/bin/env bash
# CI_SAFE=true
# Test Suite: backups and installed tools never end up world-writable
# Usage: bash tests/test_no_world_write.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASSED=0
FAILED=0
pass() { echo "✓ PASS: $1"; PASSED=$((PASSED + 1)); }
fail() { echo "✗ FAIL: $1"; FAILED=$((FAILED + 1)); }

# Every rsync in the two scripts strips world-write
for script in backup-configs backup-helper-services; do
    unguarded="$(grep -E '(^|[[:space:]!])rsync -' "${REPO_ROOT}/scripts/backup/${script}.sh" | grep -vE '^[[:space:]]*#|NO_WORLD_WRITE' || true)"
    if [[ -z "$unguarded" ]] && grep -q '^NO_WORLD_WRITE="--chmod=o-w"$' "${REPO_ROOT}/scripts/backup/${script}.sh"; then
        pass "${script}: every rsync strips world-write"
    else
        fail "${script}: rsync without --chmod=o-w: ${unguarded}"
    fi
done

# gitleaks is made root-owned where it is installed
if grep -q 'chown root:root /usr/local/bin/gitleaks' "${REPO_ROOT}/scripts/deploy/tasks/task-ph1-07-init-git-repo.sh"; then
    pass "gitleaks install sets owner root:root"
else
    fail "gitleaks install does not set the owner"
fi

# Behaviour: run the helper backup on a world-writable data folder.
# openrsync (macOS) ignores --chmod, so this needs GNU rsync, as on the server.
if rsync --version 2>/dev/null | grep -q openrsync || ! command -v yq >/dev/null; then
    echo "- SKIP: behaviour test needs GNU rsync and yq"
else
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    mkdir -p "$tmp/data/svc/sub" "$tmp/extra" "$tmp/backup"
    touch "$tmp/data/svc/sub/file" "$tmp/extra/note"
    chmod 777 "$tmp/data/svc" "$tmp/data/svc/sub" "$tmp/extra"
    chmod 666 "$tmp/data/svc/sub/file" "$tmp/extra/note"
    printf 'services:\n  svc:\n    backup:\n      paths:\n        - %s\n' "$tmp/extra" > "$tmp/services.yml"

    run_backup() {
        BACKUP_MOUNT="$tmp/backup" DATA_BASE="$tmp/data" SERVICES_CONFIG="$tmp/services.yml" \
            HELPER_BACKUP_PRUNE=false bash "${REPO_ROOT}/scripts/backup/backup-helper-services.sh" svc >/dev/null
    }
    run_backup
    sleep 1
    run_backup

    writable="$(find "$tmp/backup" -perm -002)"
    if [[ -z "$writable" ]]; then pass "copies of world-writable data are not world-writable"
    else fail "world-writable in backup: ${writable}"; fi

    links="$(find "$tmp/backup" -name file -type f -links 2 | wc -l | tr -d ' ')"
    if [[ "$links" == "2" ]]; then pass "unchanged files are still hardlinked between copies"
    else fail "expected 2 hardlinked copies, found ${links}"; fi

    if [[ -n "$(find "$tmp/data/svc" -maxdepth 0 -perm -002)" ]]; then pass "source modes are left as they are"
    else fail "the backup changed the source modes"; fi
fi

echo ""
echo "Passed: ${PASSED}  Failed: ${FAILED}"
[[ "$FAILED" -eq 0 ]]
