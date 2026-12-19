#!/usr/bin/env bash
# CI_SAFE=true
# Test Suite: ensure-backup-mount.sh against simulated failures (stubbed system tools)
# Usage: bash tests/test_ensure_backup_mount.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${REPO_ROOT}/scripts/backup/ensure-backup-mount.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAILED=0

stub() { printf '#!/bin/bash\n%s\n' "$2" > "${TMP}/bin/$1"; chmod +x "${TMP}/bin/$1"; }

# State files in $S: mounted, mapper (holds device path), busy, fsck_rc, locked
setup() {
    rm -rf "${TMP:?}"/*; mkdir -p "${TMP}"/{bin,state,run,uuid}
    export S="${TMP}/state"
    : > "${TMP}/calls"; : > "${TMP}/mail"
    echo "backup_crypt UUID=abc /root/.luks-key luks,nofail" > "${TMP}/crypttab"
    : > "${TMP}/uuid/abc"
    stub mountpoint '[[ -f "$S/mounted" ]]'
    stub findmnt 'cat "$S/mounted"'
    stub cryptsetup 'case "$1" in
status) [[ -f "$S/mapper" ]] || exit 4; echo "  device:  $(cat "$S/mapper")" ;;
close) echo close >> "$S/../calls"; rm "$S/mapper" ;;
open) echo open >> "$S/../calls"; echo "$4" > "$S/mapper" ;;
esac'
    stub e2fsck 'echo e2fsck >> "$S/../calls"; exit "$(cat "$S/fsck_rc" 2>/dev/null || echo 0)"'
    stub mount 'echo mount >> "$S/../calls"; echo rw,relatime > "$S/mounted"'
    stub umount '[[ -f "$S/busy" ]] && exit 32; echo umount >> "$S/../calls"; rm "$S/mounted"'
    stub flock '[[ "$1" == "-n" && -f "$S/locked" ]] && exit 1; exit 0'
    stub msmtp 'grep "^Subject:" >> "$S/../mail"'
}

healthy() { echo rw,relatime > "$S/mounted"; echo "${TMP}/uuid/abc" > "$S/mapper"; }
dropped() { echo "(null)" > "$S/mapper"; }   # what a USB drop leaves behind

run() {
    RC=0
    PATH="${TMP}/bin:${PATH}" ADMIN_EMAIL=admin@example.com CRYPTTAB="${TMP}/crypttab" \
        UUID_DIR="${TMP}/uuid" RUN_DIR="${TMP}/run" bash "$SCRIPT" "$@" >/dev/null 2>&1 || RC=$?
}

calls() { tr '\n' ' ' < "${TMP}/calls"; }
mails() { grep -c "$1" "${TMP}/mail" || true; }

check() {
    if [[ "$2" == "$3" ]]; then echo "PASS: $1"
    else echo "FAIL: $1 (expected '$3', got '$2')"; FAILED=1; fi
}

setup; healthy; run
check "healthy: exit 0" "$RC" 0
check "healthy: touches nothing" "$(calls)" ""
check "healthy: no email" "$(mails .)" 0

setup; dropped; run
check "dropped: exit 0" "$RC" 0
check "dropped: reopens and mounts" "$(calls)" "close open e2fsck mount "
check "dropped: recovery email" "$(mails recovered)" 1

setup; healthy; dropped; run
check "dead mount: unmounts first" "$(calls)" "umount close open e2fsck mount "

setup; healthy; echo ro,relatime > "$S/mounted"; run
check "read-only: remounts" "$(calls)" "umount e2fsck mount "

setup; dropped; rm "${TMP}/uuid/abc"; run; run
check "disk absent: exit 1" "$RC" 1
check "disk absent: one email for two runs" "$(mails FAILED)" 1
check "disk absent: mapper left alone" "$(calls)" ""
: > "${TMP}/uuid/abc"; run
check "disk back: recovers" "$(mails recovered)" 1

setup; dropped; echo 4 > "$S/fsck_rc"; run
check "fsck errors: exit 1" "$RC" 1
check "fsck errors: not mounted" "$(calls)" "close open e2fsck "

setup; healthy; dropped; : > "$S/busy"; run
check "busy mount: exit 1, nothing closed" "${RC}:$(calls)" "1:"

setup; dropped; : > "$S/locked"; run
check "backup running: deferred" "${RC}:$(calls)" "0:"
run --from-backup
check "called by backup: recovers" "$(calls)" "close open e2fsck mount "

setup; dropped; : > "${TMP}/run/backup-mount.paused"; run
check "paused: nothing done" "${RC}:$(calls)" "0:"

setup; dropped; run --dry-run
check "dry-run: nothing done" "${RC}:$(calls):$(mails .)" "0::0"

setup; : > "${TMP}/crypttab"; run
check "no DAS configured: exit 0, no email" "${RC}:$(mails .)" "0:0"

exit "$FAILED"
