#!/usr/bin/env bash
# CI_SAFE=true
# Test Suite: helper-service backup retention and hardlinked copies
# Usage: bash tests/test_prune_helper_backups.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRUNE="${REPO_ROOT}/scripts/backup/prune-helper-backups.sh"
HELPER="${REPO_ROOT}/scripts/backup/backup-helper-services.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAILED=0
SVC="${TMP}/helper-services/app"

check() {
    if [[ "$2" == "$3" ]]; then echo "PASS: $1"
    else echo "FAIL: $1 (expected '$3', got '$2')"; FAILED=1; fi
}
reset() { rm -rf "${TMP:?}"/*; mkdir -p "$SVC"; }
copy() { mkdir -p "${SVC}/data-$1"; }
left() { (cd "$SVC" && LC_ALL=C ls -1 | sed 's/^data-//' | tr '\n' ' '); }
# prune <daily> <weekly> <monthly> [args]
prune() {
    RC=0
    OUT=$(BACKUP_MOUNT="$TMP" HELPER_BACKUP_KEEP_DAILY="$1" HELPER_BACKUP_KEEP_WEEKLY="$2" \
        HELPER_BACKUP_KEEP_MONTHLY="$3" bash "$PRUNE" "${@:4}" 2>&1) || RC=$?
}

reset; copy 20261201_020000; copy 20261202_020000; copy 20261203_020000; copy 20261203_110000
prune 2 0 0
check "daily: newest copy of each of the last 2 days" "$(left)" "20261202_020000 20261203_110000 "

# 2026-12-06 is a Sunday, 2026-12-07 a Monday
reset; copy 20261130_020000; copy 20261206_020000; copy 20261207_020000
prune 0 2 0
check "weekly: weeks start on Monday" "$(left)" "20261206_020000 20261207_020000 "

reset; copy 20250115_020000; copy 20261031_020000; copy 20261101_020000; copy 20261130_020000; copy 20261201_020000
prune 0 0 3
check "monthly: newest copy of each of the last 3 months" "$(left)" "20261031_020000 20261130_020000 20261201_020000 "

reset; copy 20260101_020000; copy 20260102_020000
prune 0 0 0
check "newest copy survives zero counts" "$(left)" "20260102_020000 "

reset; copy 20261201_020000; copy 20261202_020000
mkdir "${SVC}/pre-upgrade.images" "${SVC}/data-manual"; : > "${SVC}/rollback.archive.gz"
copy 20261130_020000.partial; copy 20261203_020000.partial
prune 1 0 0
check "other names stay; only older partials go" "$(left)" \
    "20261202_020000 20261203_020000.partial manual pre-upgrade.images rollback.archive.gz "

reset; copy 20261201_020000; copy 20261202_020000
prune 1 0 0 --dry-run
check "dry-run deletes nothing" "$(left)" "20261201_020000 20261202_020000 "
check "dry-run lists the candidate" "$(echo "$OUT" | grep -c 'would delete app/data-20261201_020000')" 1

prune x 0 0
check "bad count: exit 3, nothing deleted" "${RC}:$(left)" "3:20261201_020000 20261202_020000 "

# Real backup run: hardlinks, rename on success, opt-in pruning
if command -v yq >/dev/null && command -v rsync >/dev/null; then
    reset; mkdir -p "${TMP}/data/app"; echo unchanged > "${TMP}/data/app/file"
    printf 'services:\n  app:\n    enabled: true\n' > "${TMP}/services.yml"
    backup() {
        BACKUP_MOUNT="$TMP" DATA_BASE="${TMP}/data" SERVICES_CONFIG="${TMP}/services.yml" \
            HELPER_BACKUP_PRUNE="$1" bash "$HELPER" app >/dev/null 2>&1
    }
    copy 20250101_020000; copy 20250102_020000
    backup false
    check "pruning is off by default" "$(ls "$SVC" | wc -l | tr -d ' ')" 3
    first=$(ls "$SVC" | tail -1); sleep 1; backup false; second=$(ls "$SVC" | tail -1)
    check "unchanged file is hardlinked" "$([[ "${SVC}/${first}/file" -ef "${SVC}/${second}/file" ]] && echo yes)" yes
    check "no partial left after success" "$(find "$SVC" -maxdepth 1 -name "*.partial" | wc -l | tr -d " ")" 0
    sleep 1; HELPER_BACKUP_KEEP_DAILY=1 HELPER_BACKUP_KEEP_WEEKLY=1 HELPER_BACKUP_KEEP_MONTHLY=1 backup true
    check "enabled: old copies pruned after backup" "$(find "$SVC" -maxdepth 1 -name "data-2025*" | wc -l | tr -d " ")" 0
else
    echo "SKIP: backup integration (yq or rsync missing)"
fi

exit "$FAILED"
