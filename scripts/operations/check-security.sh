#!/bin/bash
set -euo pipefail
# Security governance check — fail on risky grants that have no recorded exception
# Usage: check-security.sh [repo-root]
# Exceptions: configs/security-exceptions.conf, one per line: rule|file|line|reason
#   "line" is the whole offending line without surrounding blanks.
# Exit Codes: 0=clean, 1=unrecorded use or stale exception

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
EXCEPTIONS="${ROOT}/configs/security-exceptions.conf"
SELF="scripts/operations/check-security.sh"

# name|extended regex
RULES=(
    'world-writable|(chmod|mkdir +-m|install +.*-m) +(-[A-Za-z]+ +)*(0?[0-7]?[0-7]{2}[2367]([^0-9]|$)|[ugoa]*[oa][ugoa]*\+[rx]*w)'
    'nopasswd-all|NOPASSWD: *ALL'
    'docker-group|(usermod|adduser|gpasswd +(-a|--add|-M)).*[ ,]docker([ ,"]|$)'
    'docker-socket|docker\.sock:|--privileged|privileged: *true'
)

trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; printf '%s' "${s%"${s##*[![:space:]]}"}"; }

failures=0
used=$'\n'
cd "$ROOT"
dirs=()
for d in scripts private configs .github Makefile; do [[ -e "$d" ]] && dirs+=("$d"); done

for rule in "${RULES[@]}"; do
    name="${rule%%|*}"; regex="${rule#*|}"
    while IFS=: read -r file number text; do
        [[ -z "$file" || "$file" == "$SELF" || "$file" == "configs/security-exceptions.conf" ]] && continue
        [[ "$file" == private/tests/* || "$file" == *.md ]] && continue
        line="$(trim "$text")"
        [[ "$line" == \#* ]] && continue
        key="${name}|${file}|${line}|"
        # The key must start an exception line that also gives a reason
        if [[ -f "$EXCEPTIONS" ]] && K="$key" awk 'index($0, ENVIRON["K"]) == 1 && length($0) > length(ENVIRON["K"]) { found=1 } END { exit !found }' "$EXCEPTIONS"; then
            used+="${key}"$'\n'
        else
            echo "✗ ${name}: ${file}:${number}: ${line}"
            failures=$((failures + 1))
        fi
    done < <(grep -rnIE -e "$regex" "${dirs[@]}" 2>/dev/null || true)
done

# An exception that matches nothing would silently allow the line to come back
if [[ -f "$EXCEPTIONS" ]]; then
    while IFS= read -r entry; do
        [[ -z "$entry" || "$entry" == \#* ]] && continue
        key="${entry%|*}|"
        if [[ "$used" != *$'\n'"$key"$'\n'* ]]; then
            echo "✗ stale or incomplete exception: ${entry}"
            failures=$((failures + 1))
        fi
    done < "$EXCEPTIONS"
fi

if [[ "$failures" -gt 0 ]]; then
    echo "Security check failed: ${failures}. Remove the grant, or record it in configs/security-exceptions.conf with a reason."
    exit 1
fi
echo "✓ Security check: every risky grant has a recorded exception"
