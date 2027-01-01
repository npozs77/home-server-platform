#!/bin/bash
# CI_SAFE=true
# A listing piped into `grep -q` fails under pipefail: grep stops at the first
# match and the writer dies with SIGPIPE, so a running container looks missing.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
UTILS="${REPO}/scripts/operations/utils"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAILS=0

ok() { echo "  ok   $1"; }
no() { echo "  FAIL $1"; FAILS=$((FAILS + 1)); }

# A docker that is still writing after the matching line
cat >"${TMP}/docker" <<'STUB'
#!/bin/bash
[[ "$1" == inspect ]] && { echo healthy; exit 0; }
for name in caddy netdata pihole; do echo "$name"; done
sleep 0.2
for i in 1 2 3; do echo "other-$i" || exit 141; done
STUB
chmod +x "${TMP}/docker"

for check in validate_caddy_service validate_netdata_service validate_dns_service; do
    if PATH="${TMP}:${PATH}" bash -c 'set -euo pipefail
        source "$1/output-utils.sh"; source "$1/validation-infrastructure-utils.sh"; "$2"' \
        _ "$UTILS" "$check" >"${TMP}/out" 2>&1; then
        ok "$check finds a running container"
    else
        no "$check finds a running container"; tail -n 3 "${TMP}/out"
    fi
done

pattern='(docker (ps|network ls)|pdbedit -L|ollama list)[^|]*\| *grep -[a-zA-Z]*q'
found="$(grep -rnE "$pattern" "${REPO}/scripts" "${REPO}/private/scripts" 2>/dev/null | grep -v -- '--filter' || true)"
if [[ -z "$found" ]]; then
    ok "no listing is piped into grep -q"
else
    no "no listing is piped into grep -q"; head -n 10 <<<"$found"
fi

[[ $FAILS -eq 0 ]]
