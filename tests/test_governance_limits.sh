#!/usr/bin/env bash
# CI_SAFE=true
# Test Suite: Governance limits (single source of truth)
# Purpose: scripts/operations/utils/governance-limits.sh defines every script-size
#   limit; validators and tests read them from there. Verifies the values, the
#   two-tier loc_check policy (warn over the limit, fail only over limit x factor),
#   environment overrides, that sourcing is side-effect free, and that no copy of
#   the old hardcoded numbers is left behind in the validators.
# Usage: bash tests/test_governance_limits.sh

set -uo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
PASSED=0; FAILED=0
pass() { echo -e "${GREEN}✓ PASS${NC}: $1"; PASSED=$((PASSED + 1)); }
fail() { echo -e "${RED}✗ FAIL${NC}: $1"; FAILED=$((FAILED + 1)); }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${REPO_ROOT}/scripts/operations/utils/governance-limits.sh"
VALIDATOR="${REPO_ROOT}/scripts/operations/validate-governance.sh"
WIKI_UTILS="${REPO_ROOT}/scripts/operations/utils/validation-wiki-llm-utils.sh"

echo "========================================"
echo "Governance Limits Test Suite"
echo "========================================"

[[ -f "$LIB" ]] && pass "governance-limits.sh exists" || { fail "governance-limits.sh exists"; exit 1; }
[[ -x "$LIB" ]] && pass "is executable" || fail "is executable"
[[ "$(head -n1 "$LIB")" == "#!/bin/bash" ]] && pass "bash shebang" || fail "shebang"
grep -q 'set -euo pipefail' "$LIB" && pass "declares strict mode (for direct execution)" || fail "strict mode missing"
bash -n "$LIB" 2>/dev/null && pass "valid syntax" || fail "syntax"

# Run a snippet in a clean bash with the lib sourced (env overrides allowed via prefix)
lib() { bash -c "source '$LIB'; $1" 2>&1; }

# --- values (the policy: raising these is a deliberate one-line change in the lib) ---
[[ "$(lib 'echo $LOC_LIMIT_DEPLOY')" == "400" ]]      && pass "deploy limit 400" || fail "deploy limit"
[[ "$(lib 'echo $LOC_LIMIT_TASK')" == "250" ]]        && pass "task limit 250" || fail "task limit"
[[ "$(lib 'echo $LOC_LIMIT_UTIL')" == "400" ]]        && pass "util limit 400" || fail "util limit"
[[ "$(lib 'echo $LOC_LIMIT_OPS')" == "300" ]]         && pass "ops/backup limit 300" || fail "ops limit"
[[ "$(lib 'echo $LOC_LIMIT_HEALTHCHECK')" == "150" ]] && pass "health-check cap 150" || fail "health-check cap"
[[ "$(lib 'echo $LOC_LIMIT_LOGUTILS')" == "100" ]]    && pass "log-utils cap 100" || fail "log-utils cap"
[[ "$(lib 'echo $LOC_HARD_FACTOR')" == "2" ]]         && pass "hard factor 2" || fail "hard factor"

# --- loc_check: ok / warn / fail boundaries ---
[[ "$(lib 'loc_check 250 250')" == "ok" ]]    && pass "at the limit → ok" || fail "at limit"
[[ "$(lib 'loc_check 251 250')" == "warn" ]]  && pass "just over the limit → warn (not fail)" || fail "just over"
[[ "$(lib 'loc_check 500 250')" == "warn" ]]  && pass "at limit x factor → warn" || fail "at ceiling"
[[ "$(lib 'loc_check 501 250')" == "fail" ]]  && pass "over limit x factor → fail" || fail "over ceiling"
[[ "$(lib 'loc_check 0 250')" == "ok" ]]      && pass "empty file → ok" || fail "empty"

# --- environment override and hard factor are honoured ---
[[ "$(LOC_LIMIT_TASK=999 lib 'echo $LOC_LIMIT_TASK')" == "999" ]] && pass "env override wins" || fail "env override"
[[ "$(LOC_HARD_FACTOR=3 lib 'loc_check 700 250')" == "warn" ]] && pass "hard factor override honoured" || fail "factor override"

# --- sourcing must not change the caller's shell options (tests rely on this) ---
opts="$(bash -c 'set +e; set +u; before=$-; source "'"$LIB"'"; after=$-; [[ "$before" == "$after" ]] && echo same || echo "changed:$before->$after"' 2>&1)"
[[ "$opts" == "same" ]] && pass "sourcing leaves shell options (-e/-u) untouched" || fail "sourcing changed options: $opts"
bash -c "source '$LIB'; source '$LIB'; echo ok" >/dev/null 2>&1 && pass "idempotent when sourced twice" || fail "double source"

# --- no leftover hardcoded copies in the validators ---
grep -q 'governance-limits.sh' "$VALIDATOR" && pass "validate-governance.sh uses the shared limits" || fail "validator not wired"
grep -qE '^(DEPLOYMENT_SCRIPT_LIMIT|TASK_MODULE_LIMIT|UTILITY_LIBRARY_LIMIT)=[0-9]' "$VALIDATOR" \
    && fail "validate-governance.sh still hardcodes a limit" || pass "validate-governance.sh has no hardcoded limit"
grep -q 'governance-limits.sh' "$WIKI_UTILS" && pass "validation-wiki-llm-utils.sh uses the shared limits" || fail "wiki utils not wired"
grep -qE 'local (DEPLOY|TASK|UTIL)_LIMIT=[0-9]' "$WIKI_UTILS" && fail "wiki utils still hardcode a limit" || pass "wiki utils have no hardcoded limit"

# --- tests that carry size limits read them from the library ---
missing=""
for t in phase1_scripts phase2_scripts phase3_scripts phase4_scripts phase4_provisioning phase5_scripts phase6_scripts \
         phase4_property_loc_governance phase5_property_loc_governance backup_alerting core_service_update \
         governance_validation infra_service_update photo_prep_scripts; do
    grep -q 'governance-limits.sh' "${REPO_ROOT}/tests/test_${t}.sh" || missing="${missing} ${t}"
done
[[ -z "$missing" ]] && pass "all size-checking tests source governance-limits.sh" || fail "tests not using shared limits:${missing}"

# --- the repo currently fits within the ceilings (a runaway file would fail here) ---
over=""
check_dir() {  # $1=glob-dir $2=limit
    local f loc
    for f in $1; do
        [[ -f "$f" ]] || continue
        loc=$(wc -l < "$f")
        [[ "$(lib "loc_check $loc $2")" == "fail" ]] && over="${over} $(basename "$f")(${loc}>$(( $2 * 2 )))"
    done
}
check_dir "${REPO_ROOT}/scripts/deploy/deploy-phase*.sh" "$(lib 'echo $LOC_LIMIT_DEPLOY')"
check_dir "${REPO_ROOT}/scripts/deploy/tasks/task-ph*.sh" "$(lib 'echo $LOC_LIMIT_TASK')"
check_dir "${REPO_ROOT}/scripts/operations/utils/*.sh" "$(lib 'echo $LOC_LIMIT_UTIL')"
check_dir "${REPO_ROOT}/scripts/backup/*.sh" "$(lib 'echo $LOC_LIMIT_OPS')"
[[ -z "$over" ]] && pass "no script exceeds its hard ceiling" || fail "over the hard ceiling:${over}"

echo ""
echo "========================================"
echo "$((PASSED + FAILED)) checks — ${PASSED} passed, ${FAILED} failed"
echo "========================================"
[[ $FAILED -eq 0 ]] && exit 0 || exit 1
