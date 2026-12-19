#!/bin/bash
# Ensure the DAS backup volume is mounted, recovering from a USB drop.
# After a drop the LUKS mapper still points at the vanished device, so it has to
# be closed and reopened before the volume can be mounted again.
#
# Usage: ensure-backup-mount.sh [--dry-run] [--from-backup]
#   --dry-run      Report only, change nothing, send nothing
#   --from-backup  Caller is backup-all.sh and already holds the backup lock
# Pause (planned unmount): touch /run/backup-mount.paused (cleared on reboot)
# Exit: 0=mounted or nothing to do, 1=recovery failed
#
# The healthy path does no disk I/O, so it does not wake spun-down disks.

set -euo pipefail

SCRIPT_NAME="ensure-backup-mount"
# cron's default PATH lacks the sbin dirs that hold cryptsetup and e2fsck
export PATH="${PATH}:/usr/sbin:/sbin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../operations/utils/log-utils.sh"
[[ -f /opt/homeserver/configs/foundation.env ]] && source /opt/homeserver/configs/foundation.env

BACKUP_MOUNT="${BACKUP_MOUNT:-/mnt/backup}"
BACKUP_MAPPER="${BACKUP_MAPPER:-backup_crypt}"
BACKUP_KEY_FILE="${BACKUP_KEY_FILE:-/root/.luks-key}"
CRYPTTAB="${CRYPTTAB:-/etc/crypttab}"
UUID_DIR="${UUID_DIR:-/dev/disk/by-uuid}"
MAPPER_DIR="${MAPPER_DIR:-/dev/mapper}"
RUN_DIR="${RUN_DIR:-/run}"
PAUSE_FILE="${RUN_DIR}/backup-mount.paused"
FAILED_FILE="${RUN_DIR}/backup-mount.failed"
BACKUP_LOCK="${RUN_DIR}/backup-all.lock"
MOUNT_LOCK="${RUN_DIR}/backup-mount.lock"

DRY_RUN=false
FROM_BACKUP=false
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=true ;;
        --from-backup) FROM_BACKUP=true ;;
        *) log_msg "ERROR" "$SCRIPT_NAME" "Unknown argument: ${arg}"; exit 1 ;;
    esac
done

# Path of the disk behind the open mapper; fails if the mapper is not open
mapper_device() {
    local status
    status=$(cryptsetup status "$BACKUP_MAPPER" 2>/dev/null) || return 1
    echo "$status" | awk '$1 == "device:" {print $2}'
}

# False once the disk has vanished: cryptsetup then reports "(null)"
mapper_alive() {
    local dev
    dev=$(mapper_device) || return 1
    [[ -n "$dev" && -e "$dev" ]]
}

volume_healthy() {
    mountpoint -q "$BACKUP_MOUNT" && mapper_alive \
        && ! findmnt -no OPTIONS "$BACKUP_MOUNT" | grep -qE '(^|,)ro(,|$)'
}

notify() {
    send_alert_email "[HOMESERVER] $1 - $(date '+%Y-%m-%d %H:%M')" \
        "Hostname: $(hostname)\nTimestamp: $(date '+%Y-%m-%d %H:%M:%S')\nMount point: ${BACKUP_MOUNT}\n\n$2"
}

# Log every failure, but email only the first until the volume is healthy again
fail() {
    log_msg "ERROR" "$SCRIPT_NAME" "$1"
    if [[ ! -f "$FAILED_FILE" ]]; then
        notify "Backup volume recovery FAILED" "$1\n\nNo further emails until it is mounted again.\nSee docs/12-runbooks.md, 'Backup Volume Dropped'."
        echo "$1" > "$FAILED_FILE"
    fi
    exit 1
}

recovered() {
    log_msg "INFO" "$SCRIPT_NAME" "$1"
    rm -f "$FAILED_FILE"
    notify "Backup volume recovered" "$1"
}

if volume_healthy; then
    if [[ -f "$FAILED_FILE" ]] && ! $DRY_RUN; then
        recovered "Backup volume is mounted again."
    fi
    exit 0
fi

# Servers without a configured DAS have nothing to recover
UUID=$(awk -v m="$BACKUP_MAPPER" '$1 == m {sub(/^UUID=/, "", $2); print $2}' "$CRYPTTAB" 2>/dev/null || true)
if [[ -z "$UUID" ]]; then
    log_msg "WARN" "$SCRIPT_NAME" "No ${BACKUP_MAPPER} entry in ${CRYPTTAB} — nothing to recover"
    exit 0
fi
if [[ -f "$PAUSE_FILE" ]]; then
    log_msg "WARN" "$SCRIPT_NAME" "Paused by ${PAUSE_FILE} — leaving ${BACKUP_MOUNT} alone"
    exit 0
fi
if $DRY_RUN; then
    log_msg "WARN" "$SCRIPT_NAME" "dry-run: ${BACKUP_MOUNT} is unhealthy, would attempt recovery"
    exit 0
fi

# One recovery at a time; a second caller waits, then finds the volume healthy
exec 8>"$MOUNT_LOCK"
flock -w 600 8 || fail "Timed out waiting for ${MOUNT_LOCK}"
if volume_healthy; then exit 0; fi

# Never pull the volume from under a running backup
if ! $FROM_BACKUP && ! ( flock -n 7 ) 7>>"$BACKUP_LOCK"; then
    log_msg "WARN" "$SCRIPT_NAME" "Backup is running — recovery deferred"
    exit 0
fi

log_msg "WARN" "$SCRIPT_NAME" "${BACKUP_MOUNT} is unhealthy — attempting recovery"
[[ -e "${UUID_DIR}/${UUID}" ]] || fail "Backup disk (UUID ${UUID}) is not detected. Check DAS power and USB cable."

if mountpoint -q "$BACKUP_MOUNT"; then
    umount "$BACKUP_MOUNT" || fail "Cannot unmount ${BACKUP_MOUNT} (in use?)"
fi
if mapper_device >/dev/null && ! mapper_alive; then
    cryptsetup close "$BACKUP_MAPPER" || fail "Cannot close stale mapper ${BACKUP_MAPPER}"
fi
if ! mapper_device >/dev/null; then
    cryptsetup open --key-file "$BACKUP_KEY_FILE" "${UUID_DIR}/${UUID}" "$BACKUP_MAPPER" \
        || fail "Cannot open LUKS volume ${BACKUP_MAPPER}"
fi

# -p makes only safe repairs; exit 0=clean, 1=repaired, higher=needs a human
rc=0
e2fsck -p "${MAPPER_DIR}/${BACKUP_MAPPER}" || rc=$?
(( rc <= 1 )) || fail "e2fsck exited ${rc} — not mounting. Run e2fsck manually."

mount "$BACKUP_MOUNT" || fail "Cannot mount ${BACKUP_MOUNT}"
volume_healthy || fail "${BACKUP_MOUNT} mounted but still unhealthy"

recovered "Backup volume was remounted automatically (e2fsck exit ${rc}).\nRepeated messages suggest a USB cable, port or power problem."
