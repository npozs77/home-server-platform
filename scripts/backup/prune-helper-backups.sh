#!/bin/bash
# Prune Helper-Service Backup Copies — apply the retention policy
# Usage: prune-helper-backups.sh [--dry-run] [service-name]
#   No service name: every service under ${BACKUP_MOUNT}/helper-services
# Exit Codes: 0=success, 1=a deletion failed, 3=nothing to prune from
#
# Keeps the newest copy of each of the last KEEP_DAILY days, KEEP_WEEKLY weeks
# and KEEP_MONTHLY months that have copies, and always the newest copy.
# Only directories named data-YYYYMMDD_HHMMSS (and unfinished *.partial copies
# older than the newest complete one) are ever removed.

set -euo pipefail

SCRIPT_NAME="prune-helper-backups"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../operations/utils/log-utils.sh"
[[ -f /opt/homeserver/configs/foundation.env ]] && source /opt/homeserver/configs/foundation.env
[[ -f /opt/homeserver/configs/services.env ]] && source /opt/homeserver/configs/services.env

ROOT="${BACKUP_MOUNT:-/mnt/backup}/helper-services"
KEEP_DAILY="${HELPER_BACKUP_KEEP_DAILY:-14}"
KEEP_WEEKLY="${HELPER_BACKUP_KEEP_WEEKLY:-8}"
KEEP_MONTHLY="${HELPER_BACKUP_KEEP_MONTHLY:-6}"
DRY_RUN=false
SERVICE=""

for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=true ;;
        -*|*/*|.*) log_msg "ERROR" "$SCRIPT_NAME" "Invalid argument: ${arg}"; exit 3 ;;
        *) SERVICE="$arg" ;;
    esac
done

for n in "$KEEP_DAILY" "$KEEP_WEEKLY" "$KEEP_MONTHLY"; do
    [[ "$n" =~ ^[0-9]+$ ]] || { log_msg "ERROR" "$SCRIPT_NAME" "Keep counts must be numbers, got '${n}'"; exit 3; }
done
[[ -d "$ROOT" ]] || { log_msg "ERROR" "$SCRIPT_NAME" "No backup directory: ${ROOT}"; exit 3; }

# Monday-based week number since 1970 from YYYYMMDD (no GNU/BSD date differences)
week_of() {
    local y=$((10#${1:0:4})) m=$((10#${1:4:2})) d=$((10#${1:6:2}))
    (( m <= 2 )) && y=$((y - 1))
    local era=$((y / 400)) yoe=$((y % 400))
    local doy=$(( (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1 ))
    local days=$(( era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468 ))
    echo $(( (days + 3) / 7 ))
}

FAILURES=0
remove() {
    if $DRY_RUN; then
        log_msg "INFO" "$SCRIPT_NAME" "dry-run: would delete ${1#"${ROOT}"/}"
    elif rm -rf -- "$1"; then
        log_msg "INFO" "$SCRIPT_NAME" "Deleted ${1#"${ROOT}"/}"
    else
        log_msg "ERROR" "$SCRIPT_NAME" "Could not delete ${1#"${ROOT}"/}"
        FAILURES=$((FAILURES + 1))
    fi
}

prune_service() {
    local dir="$1" name path day week month keep newest=""
    local days=0 weeks=0 months=0 last_day="" last_week="" last_month="" kept=0 dropped=0
    local pattern='^data-[0-9]{8}_[0-9]{6}$'

    # Names sort by timestamp; reverse order visits the newest copy first
    while IFS= read -r name; do
        path="${dir}/${name}"
        [[ "$name" =~ $pattern && -d "$path" && ! -L "$path" ]] || continue
        day="${name:5:8}"; month="${name:5:6}"; week=$(week_of "$day")
        keep=false
        [[ -z "$newest" ]] && { newest="$name"; keep=true; }
        if [[ "$day" != "$last_day" ]]; then
            days=$((days + 1)); last_day="$day"
            (( days <= KEEP_DAILY )) && keep=true
        fi
        if [[ "$week" != "$last_week" ]]; then
            weeks=$((weeks + 1)); last_week="$week"
            (( weeks <= KEEP_WEEKLY )) && keep=true
        fi
        if [[ "$month" != "$last_month" ]]; then
            months=$((months + 1)); last_month="$month"
            (( months <= KEEP_MONTHLY )) && keep=true
        fi
        if $keep; then kept=$((kept + 1)); else dropped=$((dropped + 1)); remove "$path"; fi
    done < <(ls -1 "$dir" | LC_ALL=C sort -r)

    # Leftovers of failed runs; a newer one may be a copy still being written
    for path in "$dir"/data-*.partial; do
        [[ -d "$path" && -n "$newest" ]] || continue
        name="${path##*/}"
        if [[ "${name%.partial}" < "$newest" ]]; then remove "$path"; fi
    done

    local verb="deleted"; $DRY_RUN && verb="would be deleted"
    log_msg "INFO" "$SCRIPT_NAME" "${dir##*/}: ${kept} copies kept, ${dropped} ${verb}"
}

for dir in "$ROOT"/${SERVICE:-*}; do
    [[ -d "$dir" ]] || continue
    prune_service "$dir"
done

(( FAILURES == 0 )) || exit 1
