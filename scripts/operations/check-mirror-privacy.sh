#!/bin/bash
set -euo pipefail
# Mirror Privacy Check — locally prove the public mirror leaks no private content.
# Purpose: replicate .github/workflows/mirror-public.yml's strip + verification
#          gate in a throwaway clone, so you can confirm BEFORE merging to main
#          that no private markers survive the history rewrite.
# Usage: bash scripts/operations/check-mirror-privacy.sh [branch]
#   branch — branch to simulate the mirror from (default: current branch)
#   For the checked-out branch, uncommitted and untracked (not ignored) files
#   are checked too, so a leak shows before it is committed.
# Exit Codes: 0=clean (no leak), 1=private content would leak / prerequisite missing

SCRIPT_NAME="check-mirror-privacy"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BRANCH="${1:-$(git -C "$REPO_ROOT" symbolic-ref --short HEAD 2>/dev/null || echo main)}"
REDACTIONS="${REPO_ROOT}/.github/mirror-redactions.txt"

# Private markers the mirror must never publish (mirror gate uses the same set).
MARKERS='ff[-_]tool|family[-_]financ|REDACTED|musivault[-]discogs[-]sync'

if ! command -v git-filter-repo &>/dev/null && ! git filter-repo --version &>/dev/null 2>&1; then
    echo "ERROR: git-filter-repo not installed (pip install git-filter-repo)" >&2
    exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SIM="${WORK}/mirror-sim"

echo "[${SCRIPT_NAME}] cloning ${BRANCH} into a throwaway repo..."
git clone -q --branch "$BRANCH" "$REPO_ROOT" "$SIM"
cp "$REDACTIONS" "${WORK}/redactions.txt"

# Lay the uncommitted state over the clone and commit it there (never in the repo)
overlay_worktree() {
    local path changed=0
    while IFS= read -r -d '' path; do
        rm -rf "${SIM:?}/${path}"
        if [[ -e "${REPO_ROOT}/${path}" || -L "${REPO_ROOT}/${path}" ]]; then
            mkdir -p "$(dirname "${SIM}/${path}")"
            cp -pR "${REPO_ROOT}/${path}" "${SIM}/${path}"
        fi
        changed=$((changed + 1))
    done < <(git -C "$REPO_ROOT" diff -z --name-only --no-renames HEAD
             git -C "$REPO_ROOT" ls-files -z --others --exclude-standard)
    [[ "$changed" -eq 0 ]] && return 0
    echo "[${SCRIPT_NAME}] including ${changed} uncommitted or untracked file(s)..."
    git -C "$SIM" add -A
    git -C "$SIM" -c user.name=mirror-check -c user.email=mirror-check@localhost \
        commit -q --no-verify --no-gpg-sign --allow-empty -m "uncommitted changes"
}
if [[ "$BRANCH" == "$(git -C "$REPO_ROOT" symbolic-ref --short HEAD 2>/dev/null || true)" ]]; then
    overlay_worktree
fi
cd "$SIM"

echo "[${SCRIPT_NAME}] running the mirror strip (paths + glob + replace-text)..."
git filter-repo --invert-paths \
    --path .kiro/ --path input/ --path private/ --path .gitleaks.toml --path .gitleaksignore --path .github/ \
    --path-glob '*REDACTED*' \
    --replace-text "${WORK}/redactions.txt" \
    --force >/dev/null

echo "[${SCRIPT_NAME}] verifying no private markers survive across ALL history..."
# shellcheck disable=SC2046  # intentional: rev-list must word-split into args
if git grep -nIiE "$MARKERS" $(git rev-list --all) -- . 2>/dev/null; then
    echo "✗ LEAK: private content would reach the public mirror (see matches above)" >&2
    exit 1
fi

COMMITS="$(git rev-list --all | wc -l | tr -d ' ')"
echo "✓ clean: no private markers across all ${COMMITS} filtered commits"
