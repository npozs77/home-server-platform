#!/bin/bash
# Jellyfin Backup Script — consistent snapshot of the Jellyfin config/database
# Purpose: Nightly config/database backup (run by backup-all.sh) and the restore
#          point before a Jellyfin upgrade (12.x database migrations are one-way).
#          Media itself is not copied (it lives on the data disk, see docs/05-storage.md).
# Usage: backup-jellyfin.sh [--dry-run]
# Method: Jellyfin keeps SQLite databases, which are not safe to copy while it is
#         running, so a running container is stopped for the copy and ALWAYS
#         restarted (a container that was already stopped is left stopped).
#         Snapshots are dated dirs under ${BACKUP_MOUNT}/jellyfin/; unchanged files are
#         hard-linked to the previous snapshot, so each extra snapshot costs only the
#         changes. Keeps JELLYFIN_BACKUP_KEEP snapshots (default 7).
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

SNAPSHOT="${BACKUP_DEST}/config-$(date '+%Y%m%d_%H%M%S')"
if $DRY_RUN; then
    log_msg "INFO" "$SCRIPT_NAME" "dry-run: would stop ${CONTAINER}, rsync ${CONFIG_DIR} → ${SNAPSHOT}, restart ${CONTAINER}, keep ${KEEP_SNAPSHOTS} snapshots"
    exit 0
fi

WAS_RUNNING=false
docker inspect --format='{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -q true && WAS_RUNNING=true
restart_if_needed() { $WAS_RUNNING && docker start "$CONTAINER" >/dev/null 2>&1 || true; }
trap restart_if_needed EXIT   # Jellyfin must come back even if the copy fails

mkdir -p "$BACKUP_DEST"
$WAS_RUNNING && { log_msg "INFO" "$SCRIPT_NAME" "Stopping ${CONTAINER} for a consistent copy..."; docker stop "$CONTAINER" >/dev/null; }

PREV_SNAPSHOT="$(find "$BACKUP_DEST" -maxdepth 1 -type d -name 'config-*' | sort -r | head -n1)"
log_msg "INFO" "$SCRIPT_NAME" "Copying ${CONFIG_DIR} → ${SNAPSHOT}${PREV_SNAPSHOT:+ (hard-linking unchanged files to ${PREV_SNAPSHOT##*/})}"
if ! rsync -a ${PREV_SNAPSHOT:+--link-dest="$PREV_SNAPSHOT"} "$CONFIG_DIR/" "${SNAPSHOT}/"; then
    rm -rf "$SNAPSHOT"
    log_msg "ERROR" "$SCRIPT_NAME" "rsync failed for ${CONFIG_DIR}"
    send_alert_email "[HOMESERVER] Backup FAILED - $(date '+%Y-%m-%d')" \
        "Hostname: $(hostname)\nTimestamp: $(date '+%Y-%m-%d %H:%M:%S')\nComponent: ${SCRIPT_NAME}\n\nError: rsync failed for ${CONFIG_DIR}"
    exit 1
fi

restart_if_needed; trap - EXIT
log_msg "INFO" "$SCRIPT_NAME" "Snapshot complete: $(du -sh "$SNAPSHOT" | cut -f1) — ${CONTAINER} restarted"

# Prune: keep only the newest KEEP_SNAPSHOTS
find "$BACKUP_DEST" -maxdepth 1 -type d -name 'config-*' | sort -r | tail -n +$((KEEP_SNAPSHOTS + 1)) | while read -r old; do
    log_msg "INFO" "$SCRIPT_NAME" "Pruning old snapshot ${old}"
    rm -rf "$old"
done
exit 0
