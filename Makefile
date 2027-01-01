# Homeserver — operator front-door.
# `make` (no target) prints help. Targets mirror the exact commands used by CI
# and by day-to-day operations, so you don't have to remember them.
#
# Location-aware: server-directed targets (deploy, validate, server-status)
# adapt to WHERE `make` runs — locally on the server, or over SSH from a dev
# machine. See "location awareness" below.

# --- configurable variables ---
# SERVER is the SSH alias defined in your ~/.ssh/config (NOT an IP/hostname —
# ssh resolves the real HostName/User/IdentityFile from that alias). It is a
# local, machine-specific nickname, so it is not PII and is safe to default here.
#
# Precedence (highest first):
#   1. command-line argument   →  make deploy SERVER=other-host
#   2. environment variable    →  SERVER=other-host make deploy
#   3. the default below       →  homeserver
# To change the default permanently, edit this line manually. There is no env
# file for this on the dev machine — the SSH alias lives in ~/.ssh/config.
SERVER ?= homeserver
# Optional SSH alias whose key can only read status; used for the health checks.
STATUS_HOST ?= hs-status
BRANCH ?= main
PHASE ?=
SERVICE ?=
ARGS ?=
REMOTE ?= origin
SERVER_DIR ?= /opt/homeserver

SHELL := /bin/bash
.DEFAULT_GOAL := help

# --- location awareness ---
# The server is the checkout at $(SERVER_DIR). If this Makefile lives there, we
# are ON the server → run server commands locally in $(CURDIR). Otherwise we are
# on a dev machine → prefix with ssh and cd into $(SERVER_DIR). This makes the
# same `make deploy` work from either place, and prevents a server-directed
# command from running against a local (non-server) checkout by mistake.
ON_SERVER := $(shell [ "$(CURDIR)" = "$(SERVER_DIR)" ] && echo 1 || echo 0)
ifeq ($(ON_SERVER),1)
  WHERE = server (local, $(SERVER_DIR))
else
  WHERE = dev machine (ssh $(SERVER))
endif

# srun = run a command in the server checkout, from either location.
# On the server: `bash -c 'cd DIR && CMD'`.
# On a dev machine: `ssh SERVER 'cd DIR && CMD'` — the whole remote command is
# ONE quoted argument, so nothing (e.g. the part after &&) leaks to the local
# shell. Usage:  $(call srun,<command>)
ifeq ($(ON_SERVER),1)
  srun = bash -c 'cd $(SERVER_DIR) && $(1)'
else
  srun = ssh $(SERVER) 'cd $(SERVER_DIR) && $(1)'
endif

# --- help ---
.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z0-9_-]+:.*?## ' $(MAKEFILE_LIST) \
		| awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "Running from: $(WHERE)"
	@echo "Variables: SERVER=$(SERVER) BRANCH=$(BRANCH) REMOTE=$(REMOTE) SERVER_DIR=$(SERVER_DIR) [PHASE=N]"

# ============================================================================
# Quality gates — run in the repo, from anywhere (mirror .github/workflows/ci.yml)
# ============================================================================
.PHONY: quality
quality: test lint governance secrets ## Run all local CI gates (test + lint + governance + secrets)
	@echo "✓ quality: all local CI gates passed"

.PHONY: test
test: ## Run CI-safe test suites (tests/run-all.sh --ci)
	bash tests/run-all.sh --ci

.PHONY: test-all
test-all: ## Run ALL test suites, including non-CI-safe ones
	bash tests/run-all.sh

.PHONY: lint
lint: ## Shellcheck all scripts/ at -S warning (as CI does)
	find scripts/ -name '*.sh' -print0 | xargs -0 shellcheck -S warning

.PHONY: governance
governance: ## Validate governance (script sizes, patterns, executable bits)
	bash scripts/operations/validate-governance.sh

.PHONY: secrets
secrets: ## Scan for committed secrets with gitleaks (skips gracefully if not installed)
	@if command -v gitleaks >/dev/null 2>&1; then \
		gitleaks detect --source . --config .gitleaks.toml --no-banner; \
	else \
		echo "⚠ gitleaks not installed locally — CI runs it; skipping"; \
	fi

.PHONY: mirror-check
mirror-check: ## Dry-run the public-mirror filter locally and prove no private content leaks
	@bash scripts/operations/check-mirror-privacy.sh

# ============================================================================
# Server operations — location-aware (local on server, ssh from dev machine)
# ============================================================================
.PHONY: deploy
deploy: ## Converge the server to origin/$(BRANCH) (fetch + reset --hard), then health checks
	$(call srun,bash scripts/operations/utils/deploy-update.sh $(BRANCH))
	$(after_deploy)

.PHONY: deploy-force
deploy-force: ## Same as deploy, but approve discarding server-side local changes
	$(call srun,bash scripts/operations/utils/deploy-update.sh $(BRANCH) --force)
	$(after_deploy)

# On the server the checks run with sudo. Elsewhere they run through the status
# key; `ssh -G` echoes the alias back as the host name when it is not configured.
ifeq ($(ON_SERVER),1)
  status_alias = true
  use_key = false
  run_health = sudo bash $(SERVER_DIR)/scripts/operations/validate-all.sh
else
  status_alias = [ "$$(ssh -G $(STATUS_HOST) | awk '$$1 == "hostname" {print $$2}')" != "$(STATUS_HOST)" ]
  run_health = ssh -o BatchMode=yes -- $(STATUS_HOST) validate
  use_key = $(status_alias)
endif

# A failed check is reported; it does not undo the deploy
after_deploy = @if $(status_alias); then $(run_health) \
	|| { echo "✗ Deployed, but a health check failed or could not run." >&2; exit 1; }; \
	else echo "Health checks skipped: no SSH alias '$(STATUS_HOST)'."; fi

.PHONY: health
health: ## Run the server's health checks (read-only)
	@$(status_alias) || { echo "No SSH alias '$(STATUS_HOST)' (set STATUS_HOST)." >&2; exit 1; }
	$(run_health)

.PHONY: server-status
server-status: ## Show the server's branch, commit and number of changed files
	@if $(use_key); then ssh -o BatchMode=yes -- $(STATUS_HOST) checkout; \
	else $(call srun,git status -sb); fi

.PHONY: validate
validate: ## Run server validation (PASS/FAIL; DETAIL=1 or PHASE=N says why, full login)
	@if [ -z "$(PHASE)$(DETAIL)" ] && $(use_key); then $(run_health); \
	else $(call srun,sudo bash scripts/operations/validate-all.sh $(if $(PHASE),--phase $(PHASE),)); fi

.PHONY: update-core
update-core: ## Update a core service (SERVICE=wiki|immich|ollama|jellyfin; +ARGS="--dry-run")
	@[ -n "$(SERVICE)" ] || { echo "Usage: make update-core SERVICE=wiki [ARGS=--dry-run]"; exit 2; }
	$(call srun,sudo bash scripts/operations/update-core-service.sh $(SERVICE) $(ARGS))

.PHONY: update-infra
update-infra: ## Update a docker-run infra container (SERVICE=caddy|pihole|netdata; +ARGS="--dry-run"; pin in services.env)
	@[ -n "$(SERVICE)" ] || { echo "Usage: make update-infra SERVICE=caddy [ARGS=--dry-run]"; exit 2; }
	$(call srun,sudo bash scripts/operations/update-infra-service.sh $(SERVICE) $(ARGS))
