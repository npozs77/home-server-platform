#!/bin/bash
set -euo pipefail
# Write the gitleaks config for CI from the GITLEAKS_CONFIG secret.
# The config names real users and domains, so it is not tracked in git.
# Usage: GITLEAKS_CONFIG_TOML=... bash scripts/operations/write-gitleaks-config.sh [file]
# Exit Codes: 0=written, 1=secret missing or without rules (the scan must not run without them)

OUT="${1:-.gitleaks.toml}"

if ! grep -qF '[[rules]]' <<< "${GITLEAKS_CONFIG_TOML:-}"; then
    echo "ERROR: the GITLEAKS_CONFIG secret is missing or has no rules (docs/15-devops-workflow.md)" >&2
    exit 1
fi

printf '%s\n' "$GITLEAKS_CONFIG_TOML" > "$OUT"
