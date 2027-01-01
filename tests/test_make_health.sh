#!/bin/bash
# CI_SAFE=true
# `make health`, and the health checks that follow `make deploy`, with ssh stubbed.
# Each run writes its own log files; the temporary folder is left to the system.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
FAILS=0
RUN=0
OUT=""
LOG=""

cat >"${TMP}/ssh" <<'STUB'
#!/bin/bash
if [[ "$1" == -G ]]; then echo "hostname ${STUB_HOSTNAME:-192.0.2.1}"; exit 0; fi
echo "ssh $*" >>"$STUB_LOG"
[[ "$*" == *validate ]] && exit "${VALIDATE_RC:-0}"
exit "${DEPLOY_RC:-0}"
STUB
chmod +x "${TMP}/ssh"

run() { # run <target> [VAR=value...]
    RUN=$((RUN + 1))
    OUT="${TMP}/out.${RUN}"
    LOG="${TMP}/log.${RUN}"
    echo "start" >"$LOG"
    env "${@:2}" STUB_LOG="$LOG" PATH="${TMP}:${PATH}" make --no-print-directory -C "$REPO" "$1" >"$OUT" 2>&1
}
check() { # check <label> <command...>
    local label="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; else echo "  FAIL $label"; FAILS=$((FAILS + 1)); fi
}
fails() { ! run "$@"; }
logged() { grep -q -- "$1" "$LOG"; }
not_logged() { ! logged "$1"; }
said() { grep -q -- "$1" "$OUT"; }
last_is_validate() { tail -n 1 "$LOG" | grep -q 'hs-status validate$'; }

check "health passes" run health
check "  through the status key" logged "ssh -o BatchMode=yes -- hs-status validate"
check "  never the full login" not_logged "homeserver"
check "health fails when a check fails" fails health VALIDATE_RC=1
check "health fails without the alias" fails health STUB_HOSTNAME=hs-status
check "  and runs nothing" not_logged "^ssh"
for target in deploy deploy-force; do
    check "$target succeeds" run "$target"
    check "  and checks health last" last_is_validate
    check "$target reports a failed check" fails "$target" VALIDATE_RC=1
    check "  saying it did deploy" said "Deployed, but a health check failed"
    check "a failed $target fails" fails "$target" DEPLOY_RC=1
    check "  and runs no check" not_logged "validate"
    check "$target works without the alias" run "$target" STUB_HOSTNAME=hs-status
    check "  and says it skipped" said "Health checks skipped"
done

check "validate uses the status key" run validate
check "  never the full login" not_logged "homeserver"
check "validate DETAIL=1 uses the full login" run validate DETAIL=1
check "  with sudo" logged "homeserver.*sudo bash scripts/operations/validate-all.sh"
check "validate PHASE=2 uses the full login" run validate PHASE=2
check "  for that phase" logged "validate-all.sh --phase 2"
check "validate without the alias uses the full login" run validate STUB_HOSTNAME=hs-status
check "  with sudo" logged "homeserver.*sudo bash"
check "server-status uses the status key" run server-status
check "  asks for the checkout" logged "hs-status checkout"
check "server-status without the alias uses the full login" run server-status STUB_HOSTNAME=hs-status
check "  with git" logged "homeserver.*git status -sb"

[[ $FAILS -eq 0 ]]
