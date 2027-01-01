#!/bin/bash
# Copy the paths listed in root-owned drop-in files, and log what changed since the last run.
# Purpose: lets a tool add its server-only configuration to the config backup. The list
# <name>.paths is copied to <destination>/<name>/ and logged as backup-<name>.
# Usage: source this file after log-utils.sh, then call backup_listed_paths <drop-in dir> <destination>

set -euo pipefail

# _be_valid_path <path> — absolute, plain characters, no "..", not the whole system
_be_valid_path() {
    [[ "$1" =~ ^/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$ && "/$1/" != */../* && "/$1/" != */./* ]]
}

# _be_valid_name <name> — plain, and not a folder the config backup already uses
_be_valid_name() {
    [[ "$1" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ && ! "$1" =~ ^(homeserver|system|proton-mail-utils)$ ]]
}

# _be_report <source> <copy> <tag> — log each file that is new, changed or gone since the last run
_be_report() {
    local file rel
    while IFS= read -r file; do
        rel="${file#"$1"}"
        if [[ ! -f "$2$rel" ]]; then
            log_msg "INFO" "$3" "new since last run: $file"
        elif ! cmp -s "$file" "$2$rel"; then
            log_msg "INFO" "$3" "changed since last run: $file"
        fi
    done < <(find "$1" -type f 2>/dev/null)
    while IFS= read -r file; do
        rel="${file#"$2"}"
        [[ -f "$1$rel" ]] || log_msg "INFO" "$3" "removed since last run: $1$rel"
    done < <(find "$2" -type f 2>/dev/null)
}

# backup_listed_paths <drop-in dir> <destination> — mirror each listed path to
# <destination>/<list name><path>.
# Honours DRY_RUN. Returns 1 if a list or line is refused or a copy fails.
backup_listed_paths() {
    local list name tag path source copy failed=0
    for list in "$1"/*.paths; do
        [[ -f "$list" ]] || continue
        name="$(basename "$list" .paths)"
        tag="backup-${name}"
        if ! _be_valid_name "$name"; then
            log_msg "ERROR" "backup-listed-paths" "refused list name: ${list}"
            failed=1
            continue
        fi
        while IFS= read -r path || [[ -n "$path" ]]; do
            [[ -z "$path" || "$path" == \#* ]] && continue
            if ! _be_valid_path "$path"; then
                log_msg "ERROR" "$tag" "refused path in ${list}: ${path}"
                failed=1
                continue
            fi
            source="${BACKUP_SOURCE_ROOT:-}${path}"
            copy="$2/${name}${path}"
            if [[ ! -e "$source" ]]; then
                log_msg "WARN" "$tag" "listed path not found: ${path}"
                continue
            fi
            _be_report "$source" "$copy" "$tag"
            [[ "${DRY_RUN:-false}" == true ]] && continue
            mkdir -p "$(dirname "$copy")"
            if [[ -d "$source" ]]; then
                rsync -a --delete --chmod=o-w "${source}/" "${copy}/" || failed=1
            else
                rsync -a --chmod=o-w "$source" "$copy" || failed=1
            fi
        done <"$list"
    done
    return "$failed"
}
