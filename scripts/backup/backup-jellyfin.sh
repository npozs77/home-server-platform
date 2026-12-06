#!/bin/bash
# Jellyfin Backup Script — consistent snapshot of the Jellyfin config/database
# Purpose: Nightly config/database backup (run by backup-all.sh) and the restore
#          point before a Jellyfin upgrade (12.x database migrations are one-way).
#          Media itself is not copied (it lives on the data disk, see docs/05-storage.md).
# Usage: backup-jellyfin.sh [--dry-run]
# Method: stop (SQLite is not safe to copy live), copy to a .partial-* dir, rename
#         when complete, ALWAYS restart (an already stopped container stays stopped;
#         a failed restart alerts and exits 1). Snapshots under ${BACKUP_MOUNT}/jellyfin/
#         hard-link unchanged files; newest JELLYFIN_BACKUP_KEEP (default 7) are kept.
# Exit Codes: 0=success, 1=backup failure, 2=mount unavailable, 3=prerequisites not met

set -euo pipefail

SCRIPT_NAME="backup-jellyfin"
DRY_RUN=false
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=true ;;
        *) ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UTILS_DIR="${SCRIPT_DIR}/../operations/utils"
source "${UTILS_DIR}/log-utils.sh"

[[ -f /opt/homeserver/configs/foundation.env ]] && source /opt/homeserver/configs/foundation.env
[[ -f /opt/homeserver/configs/services.env ]] && source /opt/homeserver/configs/services.env

BACKUP_MOUNT="${BACKUP_MOUNT:-/mnt/backup}"
BACKUP_DEST="${BACKUP_MOUNT}/jellyfin"
CONFIG_DIR="${JELLYFIN_CONFIG_DIR:-/mnt/data/services/jellyfin/config}"
CONTAINER="jellyfin"
KEEP_SNAPSHOTS="${JELLYFIN_BACKUP_KEEP:-7}"

if [[ ! -d "$CONFIG_DIR" ]]; then
    log_msg "ERROR" "$SCRIPT_NAME" "Jellyfin config directory not found: ${CONFIG_DIR}"
    exit 3
fi
if ! mountpoint -q "$BACKUP_MOUNT"; then
    log_msg "ERROR" "$SCRIPT_NAME" "Mount point ${BACKUP_MOUNT} is not mounted"
    send_alert_email "[HOMESERVER] Backup FAILED - Mount unavailable - $(date '+%Y-%m-%d')" \
        "Hostname: $(hostname)\nTimestamp: $(date '+%Y-%m-%d %H:%M:%S')\nMount point: ${BACKUP_MOUNT}\nComponent: ${SCRIPT_NAME}"
    exit 2
fi

SNAPSHOT_NAME="config-$(date '+%Y%m%d_%H%M%S')"
SNAPSHOT="${BACKUP_DEST}/${SNAPSHOT_NAME}"
PARTIAL="${BACKUP_DEST}/.partial-${SNAPSHOT_NAME}"
if $DRY_RUN; then
    log_msg "INFO" "$SCRIPT_NAME" "dry-run: would stop ${CONTAINER}, rsync ${CONFIG_DIR} → ${SNAPSHOT}, restart ${CONTAINER}, keep ${KEEP_SNAPSHOTS} snapshots"
    exit 0
fi

WAS_RUNNING=false
docker inspect --format='{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true && WAS_RUNNING=true
restart_if_needed() {
    $WAS_RUNNING || return 0
    docker start "$CONTAINER" >/dev/null && return 0
    log_msg "ERROR" "$SCRIPT_NAME" "Failed to restart ${CONTAINER} — start it manually: docker start ${CONTAINER}"
    send_alert_email "[HOMESERVER] ${CONTAINER} NOT restarted after backup - $(date '+%Y-%m-%d')" \
        "Hostname: $(hostname)\nTimestamp: $(date '+%Y-%m-%d %H:%M:%S')\nComponent: ${SCRIPT_NAME}\n\nRun: docker start ${CONTAINER}"
    return 1
}
trap restart_if_needed EXIT   # Jellyfin must come back even if the copy fails

mkdir -p "$BACKUP_DEST"
rm -rf "${BACKUP_DEST}"/.partial-config-*   # leftovers of interrupted runs
$WAS_RUNNING && { log_msg "INFO" "$SCRIPT_NAME" "Stopping ${CONTAINER} for a consistent copy..."; docker stop "$CONTAINER" >/dev/null; }

PREV_SNAPSHOT="$(find "$BACKUP_DEST" -maxdepth 1 -type d -name 'config-*' | sort -r | head -n1)"
log_msg "INFO" "$SCRIPT_NAME" "Copying ${CONFIG_DIR} → ${SNAPSHOT}${PREV_SNAPSHOT:+ (hard-linking unchanged files to ${PREV_SNAPSHOT##*/})}"
if ! rsync -a ${PREV_SNAPSHOT:+--link-dest="$PREV_SNAPSHOT"} "$CONFIG_DIR/" "${PARTIAL}/"; then
    rm -rf "$PARTIAL"
    log_msg "ERROR" "$SCRIPT_NAME" "rsync failed for ${CONFIG_DIR}"
    send_alert_email "[HOMESERVER] Backup FAILED - $(date '+%Y-%m-%d')" \
        "Hostname: $(hostname)\nTimestamp: $(date '+%Y-%m-%d %H:%M:%S')\nComponent: ${SCRIPT_NAME}\n\nError: rsync failed for ${CONFIG_DIR}"
    exit 1
fi

mv "$PARTIAL" "$SNAPSHOT"

trap - EXIT
RESTART_RC=0
restart_if_needed || RESTART_RC=1
log_msg "INFO" "$SCRIPT_NAME" "Snapshot complete: $(du -sh "$SNAPSHOT" | cut -f1)"

# Prune: keep only the newest KEEP_SNAPSHOTS
find "$BACKUP_DEST" -maxdepth 1 -type d -name 'config-*' | sort -r | tail -n +$((KEEP_SNAPSHOTS + 1)) | while read -r old; do
    log_msg "INFO" "$SCRIPT_NAME" "Pruning old snapshot ${old}"
    rm -rf "$old"
done
exit "$RESTART_RC"
