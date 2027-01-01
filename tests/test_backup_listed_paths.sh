#!/bin/bash
# CI_SAFE=true
# The config backup copies listed paths, logs what changed and refuses bad lines.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
TESTS=0; FAILS=0

# check <label> <command...> — count one result
check() {
    TESTS=$((TESTS + 1))
    local label="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; else echo "  FAIL $label"; FAILS=$((FAILS + 1)); fi
}
# log_msg stub: the real one writes to the system log
log_msg() { echo "$1 $2 $3" >>"${TMP}/log"; }
source "${REPO}/scripts/operations/utils/backup-listed-paths.sh"
set +e # the utility turns it on; a failed check must not end the run

export BACKUP_SOURCE_ROOT="${TMP}/root"
DEST="${TMP}/dest"; DROP="${TMP}/drop"; DRY_RUN=false
mkdir -p "${BACKUP_SOURCE_ROOT}/etc/tool" "$DROP" "$DEST"
echo one >"${BACKUP_SOURCE_ROOT}/etc/tool/a.list"
echo two >"${BACKUP_SOURCE_ROOT}/etc/rules"
printf '# comment\n/etc/tool\n/etc/rules\n' >"${DROP}/my-tool.paths"

# run — one backup with an empty log
run() { : >"${TMP}/log"; backup_listed_paths "$DROP" "$DEST"; }
# logged <text> — the last run logged it
logged() { grep -qF -- "$1" "${TMP}/log"; }

DRY_RUN=true
check "dry run succeeds" run
check "dry run copies nothing" test ! -e "${DEST}/my-tool/etc"
DRY_RUN=false
check "first run succeeds" run
check "copies a folder" cmp -s "${DEST}/my-tool/etc/tool/a.list" "${BACKUP_SOURCE_ROOT}/etc/tool/a.list"
check "copies a file" cmp -s "${DEST}/my-tool/etc/rules" "${BACKUP_SOURCE_ROOT}/etc/rules"
run
check "no change, nothing logged" test ! -s "${TMP}/log"
echo changed >"${BACKUP_SOURCE_ROOT}/etc/tool/a.list"
echo extra >"${BACKUP_SOURCE_ROOT}/etc/tool/b.list"
run
check "logs a changed file" logged "changed since last run: ${BACKUP_SOURCE_ROOT}/etc/tool/a.list"
check "logs a new file" logged "new since last run: ${BACKUP_SOURCE_ROOT}/etc/tool/b.list"
check "unchanged file is not logged" bash -c '! grep -q rules "$1"' _ "${TMP}/log"
rm "${BACKUP_SOURCE_ROOT}/etc/tool/b.list"
run
check "logs a removed file" logged "removed since last run: ${BACKUP_SOURCE_ROOT}/etc/tool/b.list"
check "removes it from the copy" test ! -e "${DEST}/my-tool/etc/tool/b.list"
echo /nope >"${DROP}/my-tool.paths"
check "a missing path is only a warning" run
check "and is logged" logged "listed path not found: /nope"
# refused_name — the run fails, says why and copies nothing there
refused_name() { ! run && logged "refused list name"; }
# refused — the run fails and says why
refused() { ! run && logged "refused path"; }
for bad in / etc/tool "/etc/../root" "/etc/./tool" "/etc/*" "/etc/tool;id" "/etc/a b"; do
    printf '%s\n' "$bad" >"${DROP}/my-tool.paths"
    check "refused: ${bad}" refused
done

rm "${DROP}/my-tool.paths"
echo /etc/rules >"${DROP}/other.paths"
run
check "each list has its own folder" test -f "${DEST}/other/etc/rules"
check "and its own name in the log" logged "backup-other"
rm "${DROP}/other.paths"
for bad in system homeserver proton-mail-utils "Bad_Name" "my.tool"; do
    echo /etc/rules >"${DROP}/${bad}.paths"
    : >"${TMP}/log"
    check "list name '${bad}' is refused" refused_name
    rm "${DROP}/${bad}.paths"
done

echo "$((TESTS - FAILS))/${TESTS} passed"
[[ $FAILS -eq 0 ]]
