#!/bin/bash
# Strict mode only when executed directly; when sourced (tests, validators) the
# caller's shell options are left alone.
(return 0 2>/dev/null) || set -euo pipefail

# Utility Library: Governance Limits — SINGLE SOURCE OF TRUTH for script-size limits
# Purpose: Every size limit (validate-governance.sh, validation utils, tests, docs
#          reference these) lives here, so raising a limit is a one-line change.
# Policy:  Limits are ADVISORY (see .kiro/steering/project-rules.md): exceeding one
#          is a WARNING. Checks that must fail do so only above LIMIT × LOC_HARD_FACTOR
#          — a guard against runaway growth, not a style rule. When a script needs more
#          room, prefer splitting + referencing (extract a util or task), but do not
#          split just to hit a number.
# Override: any value can be overridden from the environment for an experiment,
#          e.g. LOC_LIMIT_TASK=300 bash tests/run-all.sh --ci
# Functions: loc_check
# Usage: source this file, then compare against $LOC_LIMIT_*.

[[ -n "${GOVERNANCE_LIMITS_LOADED:-}" ]] && return 0
GOVERNANCE_LIMITS_LOADED=1

# Lines of code per script category (raw `wc -l` in tests; validate-governance.sh
# counts non-blank, non-comment lines against the same numbers).
: "${LOC_LIMIT_DEPLOY:=400}"        # scripts/deploy/deploy-phase{N}-*.sh (orchestration)
: "${LOC_LIMIT_TASK:=250}"          # scripts/deploy/tasks/task-ph*.sh (one deployment step)
: "${LOC_LIMIT_UTIL:=400}"          # scripts/operations/utils/*.sh (shared libraries)
: "${LOC_LIMIT_OPS:=300}"           # scripts/backup/, scripts/operations/*.sh, docker-helper
: "${LOC_LIMIT_HEALTHCHECK:=150}"   # scripts/operations/monitoring/check-container-health.sh
: "${LOC_LIMIT_LOGUTILS:=100}"      # scripts/operations/utils/log-utils.sh (kept deliberately small)
: "${LOC_HARD_FACTOR:=2}"           # hard-fail ceiling = limit × factor

# Classify a size. Parameters: $1=loc, $2=limit
# Echoes: ok (within limit), warn (over limit, under hard ceiling), fail (over ceiling)
loc_check() {
    local loc="$1" limit="$2"
    if (( loc <= limit )); then echo "ok"
    elif (( loc <= limit * LOC_HARD_FACTOR )); then echo "warn"
    else echo "fail"
    fi
}
