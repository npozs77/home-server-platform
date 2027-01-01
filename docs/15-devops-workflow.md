# DevOps Workflow — Two-Repo Git Model

## Overview

This project uses a two-repo Git model for deployment and public sharing:

- **Private repo** — source of truth for all development (scripts, specs, operational context)
- **Public repo** — sanitized community mirror (scripts, example configs, generic docs)
- **Server** — pulls from private repo via read-only deploy key

## Architecture

```mermaid
graph TB
    subgraph "Dev Machine"
        DEV["Local Clone - Private Repo"]
    end

    subgraph "GitHub"
        PRIV["home-server-internal (Private)"]
        PUB["home-server-platform (Public)"]
        CI_VAL["CI Validation Workflow"]
        CI_MIR["CI Mirror Workflow"]
    end

    subgraph "Home Server"
        SRV["/opt/homeserver/ (Server Repo)"]
        DRIFT["check-drift.sh (Daily Cron)"]
        DEPLOY["deploy-update.sh"]
    end

    DEV -->|git push| PRIV
    PRIV -->|any branch push| CI_VAL
    PRIV -->|main branch push| CI_MIR
    CI_MIR -->|validate then strip + force-push| PUB
    SRV -->|git pull read-only| PRIV
    DEPLOY -->|runs| SRV
    DRIFT -->|git fetch + compare| PRIV
    DRIFT -->|email alert| ALERT["msmtp / SMTP2Go"]
```

### Data Flow

```
Developer pushes → Private Repo → CI validates → CI mirrors to Public Repo
                                              ↓
                        Server pulls (manual) ← Private Repo (deploy key, read-only)
                                              ↓
                        Drift check (daily cron) compares HEAD vs origin/main
```

## Git-Pull Deployment

The server converges to origin instead of using SCP for deployments:

1. Develop and test locally
2. Push to private repo
3. CI validates (tests + governance)
4. On server: `bash scripts/operations/utils/deploy-update.sh [branch]`
5. Script does `git fetch` + `git checkout <branch>` + `git reset --hard origin/<branch>`
   (not a merge/pull), making the server exactly equal the remote, then reports
   the deployed commit

This enforces the IaC model: the Git repo is the source of truth and the server
is a disposable checkout. Local changes on the server are drift — if any are
present the script warns, shows what would be discarded, and stops until you
approve removal (interactive confirmation, or `--force` for automation).

The server has a read-only deploy key — it can fetch/pull but never push.

### From a dev machine

```bash
make deploy                        # server to origin/main, then health checks
make deploy BRANCH=dev/my-feature  # the same for a pushed branch
make health                        # health checks only
```

After deploying, `make deploy` and `make deploy-force` run `validate-all.sh`: through the read-only SSH alias
`STATUS_HOST` (default `hs-status`), or with `sudo` when run on the server. A failed check makes the command
exit non-zero, and the deploy stays in place. Without the alias the checks are skipped, with a message.
See `docs/14-e2e-validation.md`.

## Branch-Based Testing on Server

`deploy-update.sh` accepts an optional branch argument, so you can test WIP features on the server before merging to main.

### Usage

```bash
# Pull a feature branch
bash scripts/operations/utils/deploy-update.sh dev/phase6-helper

# Return to main when done
bash scripts/operations/utils/deploy-update.sh main
```

### Workflow

1. Create a feature branch locally: `git checkout -b dev/phase6-helper`
2. Develop and commit changes
3. Push to private repo: `git push -u origin dev/phase6-helper`
4. On server, pull the branch: `bash scripts/operations/utils/deploy-update.sh dev/phase6-helper`
5. Test on server (run deployment scripts, validate services, etc.)
6. Iterate: push fixes locally, pull on server again
7. When satisfied, open a PR and merge to main
8. On server, return to main: `bash scripts/operations/utils/deploy-update.sh main`

### Notes

- Drift check is branch-aware: it compares against `origin/{current branch}`, not always `origin/main`
- A soft warning is included when the server is not on main (reminder to switch back when done)
- Always return to main after testing: `deploy-update.sh main`
- The branch must exist on the remote (push before pulling on server)

## Updating Containers

`deploy-update.sh` / `make deploy` sync **code** (scripts, configs, compose
templates) — they do not pull new Docker **images**. Image updates are separate:

- **Core platform services** (Wiki.js, Immich, Ollama/Open WebUI, Jellyfin):
  `make update-core SERVICE=<name>` — backs up (if stateful), pulls, recreates,
  validates. See `docs/17-core-service-updates.md`.
- **docker-run infra** (caddy/pihole/netdata):
  `make update-infra SERVICE=<name>` — pulls the version pinned in `services.env`,
  recreates, validates, rolls back automatically on failure. Same doc.
- **Helper-managed services** (e.g. vocabgen, musivault):
  `docker-service-helper.sh update <name>` — see `docs/16-docker-service-helper.md`.

## Drift Detection

The drift check script (`scripts/operations/monitoring/check-drift.sh`) detects when the server diverges from the repo:

- **Commits behind** — server hasn't pulled latest changes from `origin/{current branch}`
- **Non-main branch** — soft warning reminding to return to main when done
- **Local modifications** — files edited directly on server
- **Untracked files** — new files in `scripts/` or `configs/` not in repo
- **Detached HEAD** — server not on any named branch

### Modes

| Mode | Usage | Behavior |
|------|-------|----------|
| Default | Cron (daily 08:00) | Full checks + email alert on drift |
| `--warn-only` | Deploy script headers | Print warnings, no email, never blocks |

### Cron Schedule

| Time | Job |
|------|-----|
| 02:00 | backup-all.sh |
| */15 min | check-container-health.sh |
| 06:00 | watchdog.sh |
| 08:00 | check-drift.sh |

## CI Pipeline

Run `make quality` before you push. On every pull request (not on each push to a branch without one):

1. Run CI-safe tests (`bash tests/run-all.sh --ci`)
2. Shellcheck lint all `.sh` files (`shellcheck -S warning`)
3. Validate governance (script size limits)
4. Gitleaks secret scan

The scan's rules name real users and domains, so `.gitleaks.toml` is not tracked. CI writes it
from the `GITLEAKS_CONFIG` secret and fails if the secret is missing or has no rules. Set it as
an Actions secret and as a Dependabot secret, and again after every change to the file:

```bash
gh secret set GITLEAKS_CONFIG < .gitleaks.toml
gh secret set GITLEAKS_CONFIG --app dependabot < .gitleaks.toml
```

Keep rule IDs neutral (`username-1`): reports and CI logs print them.

## CI Mirror

On every push to `main` in the private repo:

1. The mirror workflow runs the CI-safe tests
2. If CI passes, mirror workflow strips private-only files from entire history
3. Sanitized content is force-pushed to public repo

Private-only files (never in public repo): `.kiro/`, `.gitleaks.toml`, `input/`, `.github/`

## Fork User Setup

Fork users can use drift detection out of the box:

1. Fork the public repo on GitHub
2. Clone to server: `git clone git@github.com:<user>/<fork>.git /opt/homeserver`
3. Copy cron file: `sudo cp configs/cron/homeserver-cron /etc/cron.d/`
4. Drift check alerts when server falls behind `origin/main`

No code changes needed — the script compares local HEAD against whatever `origin` points to.

## Multi-Machine Development

Clone the private repo on any dev machine to get the full environment:

```bash
git clone git@github.com:<user>/<private-repo>.git
```

All scripts, specs, docs, and operational context are in one place. No manual file syncing.

## Local Branch Protection

Git hooks block direct commits and pushes to `main`, enforcing a feature-branch workflow.

Install hooks (run once per clone):

```bash
bash scripts/operations/utils/install-git-hooks.sh
```

This installs:
- `pre-commit`: blocks commits on `main` + shellcheck lint on staged `.sh` files
- `pre-push`: blocks pushes to `main`

Shellcheck runs at `-S warning` severity on staged `.sh` files only. If shellcheck is not installed, it prints a warning and continues. Install with `brew install shellcheck` (macOS) or `apt install shellcheck` (Ubuntu).

Workflow: create a feature branch, commit there, push, open a PR. CI validates before merge.

Bypass when needed: `git commit --no-verify` or `git push --no-verify`
