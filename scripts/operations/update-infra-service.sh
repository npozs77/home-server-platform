#!/bin/bash
set -euo pipefail
# Infra Service Updater — pull + recreate + validate a docker-run INFRA container
# (caddy, pihole, netdata), with automatic rollback if the new one is unhealthy.
#
# Usage: update-infra-service.sh <service> [--dry-run]
#   <service>   one of: caddy | pihole | netdata
#   --dry-run   show what would happen, change nothing
#
# The target version is the explicit pin in services.env (CADDY_VERSION,
# PIHOLE_VERSION, NETDATA_VERSION) — bump it first, then run this. The container
# is created by the same definition the Phase 2 deploy tasks use
# (utils/infra-containers.sh). The new image is pulled BEFORE the old container is
# touched, so a failed pull changes nothing. Config lives in bind mounts under
# /opt/homeserver/configs/, so it survives recreation.
#
# Compose-based core services (wiki, immich, jellyfin, ...) use update-core-service.sh.
#
# Exit Codes: 0=success/already current, 1=update failed (rolled back if possible),
#             2=bad args, 3=prereq/config not met

SCRIPT_NAME="update-infra-service"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UTILS_DIR="${SCRIPT_DIR}/utils"
# shellcheck source=/dev/null
source "${UTILS_DIR}/log-utils.sh"
# shellcheck source=/dev/null
source "${UTILS_DIR}/core-service-utils.sh"     # csu_wait_healthy
# shellcheck source=/dev/null
source "${UTILS_DIR}/infra-containers.sh"

SERVICE=""
DRY_RUN=false
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=true ;;
        -*) log_msg "ERROR" "$SCRIPT_NAME" "Unknown flag: $arg"; exit 2 ;;
        *) SERVICE="$arg" ;;
    esac
done

if [[ -z "$SERVICE" ]]; then
    echo "Usage: update-infra-service.sh <caddy|pihole|netdata> [--dry-run]" >&2
    exit 2
fi
if ! infra_known "$SERVICE"; then
    log_msg "ERROR" "$SCRIPT_NAME" "'${SERVICE}' is not docker-run infra (caddy, pihole, netdata). Compose-based core services use update-core-service.sh"
    exit 2
fi

# Require an explicit pin — an update must target a deliberately chosen version.
PIN_VAR="$(infra_pin_var "$SERVICE")"
VERSION="$(infra_explicit_version "$SERVICE")"
if [[ -z "$VERSION" ]]; then
    log_msg "ERROR" "$SCRIPT_NAME" "${PIN_VAR} is not set in ${INFRA_ENV_SERVICES}. Add e.g. ${PIN_VAR}=\"$(infra_default_version "$SERVICE")\" and re-run"
    exit 3
fi
TARGET_IMAGE="$(infra_image "$SERVICE" "$VERSION")"

command -v docker &>/dev/null || { log_msg "ERROR" "$SCRIPT_NAME" "docker not found"; exit 3; }

PREV_IMAGE="$(docker inspect --format '{{.Config.Image}}' "$SERVICE" 2>/dev/null || echo "absent")"
PREV_ID="$(docker inspect --format '{{.Image}}' "$SERVICE" 2>/dev/null || echo "")"
DRY_LABEL=""; $DRY_RUN && DRY_LABEL=" (dry-run)"
log_msg "INFO" "$SCRIPT_NAME" "Updating infra service '${SERVICE}'${DRY_LABEL}: ${PREV_IMAGE} → ${TARGET_IMAGE}"

if [[ "$PREV_IMAGE" == "$TARGET_IMAGE" ]]; then
    log_msg "INFO" "$SCRIPT_NAME" "${SERVICE} already runs ${TARGET_IMAGE} — nothing to do"
    exit 0
fi

# Pi-hole: reuse the running container's password so no Proton Pass login is needed.
if [[ "$SERVICE" == "pihole" ]]; then
    PIHOLE_WEBPASSWORD="$(infra_container_env pihole WEBPASSWORD)"
    export PIHOLE_WEBPASSWORD
    [[ -n "$PIHOLE_WEBPASSWORD" ]] || log_msg "WARN" "$SCRIPT_NAME" "pihole: no WEBPASSWORD on the running container — relying on the persisted config"
    log_msg "WARN" "$SCRIPT_NAME" "pihole: LAN DNS is unavailable for about a minute while it restarts"
fi

HEALTH_TIMEOUT=90; [[ "$SERVICE" == "pihole" ]] && HEALTH_TIMEOUT=180

if $DRY_RUN; then
    log_msg "INFO" "$SCRIPT_NAME" "dry-run: would pull ${TARGET_IMAGE}, remove container '${SERVICE}', recreate it, wait ≤${HEALTH_TIMEOUT}s for healthy"
    log_msg "INFO" "$SCRIPT_NAME" "dry-run complete — no changes made"
    exit 0
fi

# 1. Pull first: a failed pull leaves the running container untouched.
log_msg "INFO" "$SCRIPT_NAME" "Pulling ${TARGET_IMAGE}..."
docker pull "$TARGET_IMAGE" || { log_msg "ERROR" "$SCRIPT_NAME" "pull failed — ${SERVICE} left running unchanged"; exit 1; }

# 2. Replace the container.
docker rm -f "$SERVICE" >/dev/null 2>&1 || true
if infra_run "$SERVICE" "$TARGET_IMAGE" >/dev/null && csu_wait_healthy "$SERVICE" "$HEALTH_TIMEOUT"; then
    log_msg "INFO" "$SCRIPT_NAME" "${SERVICE}: update complete — now $(docker inspect --format '{{.Config.Image}}' "$SERVICE")"
    log_msg "INFO" "$SCRIPT_NAME" "previous image kept locally until pruned (id ${PREV_ID:-unknown})"
    exit 0
fi

# 3. Roll back to the previous image (by id) so a bad update does not leave the service down.
log_msg "ERROR" "$SCRIPT_NAME" "${SERVICE}: new container not healthy — investigate: docker logs ${SERVICE}"
docker rm -f "$SERVICE" >/dev/null 2>&1 || true
if [[ -n "$PREV_ID" ]] && infra_run "$SERVICE" "$PREV_ID" >/dev/null && csu_wait_healthy "$SERVICE" "$HEALTH_TIMEOUT"; then
    log_msg "WARN" "$SCRIPT_NAME" "${SERVICE}: ROLLED BACK to ${PREV_IMAGE}. Set ${PIN_VAR} back in services.env until resolved"
else
    log_msg "ERROR" "$SCRIPT_NAME" "${SERVICE}: rollback ${PREV_ID:+to ${PREV_ID} }failed or impossible — recreate manually via its Phase 2 task"
fi
exit 1
