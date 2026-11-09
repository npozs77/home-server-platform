#!/bin/bash
set -euo pipefail

# Utility Library: docker-run infra containers (caddy, pihole, netdata)
# Purpose: Single source of truth for the image pin and `docker run` definition of
#          the Phase 2 infra containers. Used by the Phase 2 deploy tasks (first
#          deploy) AND by update-infra-service.sh (pull + recreate), so both always
#          create the container identically.
# Pins:    <SVC>_VERSION in services.env (CADDY_VERSION, PIHOLE_VERSION,
#          NETDATA_VERSION). If unset, INFRA_DEFAULT_* below is used (fresh deploys).
# Functions: infra_known, infra_pin_var, infra_repo, infra_default_version,
#            infra_explicit_version, infra_image, infra_container_env, infra_run
# Usage: source this file, then call.

[[ -n "${INFRA_CONTAINERS_LOADED:-}" ]] && return 0
readonly INFRA_CONTAINERS_LOADED=1

INFRA_REPO_DIR="${INFRA_REPO_DIR:-/opt/homeserver}"
INFRA_ENV_SERVICES="${INFRA_REPO_DIR}/configs/services.env"

# Tested default pins — bump together with services.env.example when upgrading.
INFRA_DEFAULT_CADDY_VERSION="2.11.9-alpine"
INFRA_DEFAULT_PIHOLE_VERSION="2026.10.1"
INFRA_DEFAULT_NETDATA_VERSION="v2.12.3"

# Returns 0 if $1 is a docker-run infra service handled here.
infra_known() {
    case "$1" in caddy|pihole|netdata) return 0 ;; *) return 1 ;; esac
}

# Echo the services.env variable name that pins a service (e.g. caddy → CADDY_VERSION).
infra_pin_var() {
    printf '%s_VERSION' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
}

# Echo the image repository for a service.
infra_repo() {
    case "$1" in
        caddy)   printf 'caddy' ;;
        pihole)  printf 'pihole/pihole' ;;
        netdata) printf 'netdata/netdata' ;;
        *) return 1 ;;
    esac
}

# Echo the built-in default version for a service.
infra_default_version() {
    case "$1" in
        caddy)   printf '%s' "$INFRA_DEFAULT_CADDY_VERSION" ;;
        pihole)  printf '%s' "$INFRA_DEFAULT_PIHOLE_VERSION" ;;
        netdata) printf '%s' "$INFRA_DEFAULT_NETDATA_VERSION" ;;
        *) return 1 ;;
    esac
}

# Echo the version pinned in the environment / services.env, or "" if not pinned.
# services.env is read in a subshell so it never leaks into the caller.
infra_explicit_version() {
    local var; var="$(infra_pin_var "$1")"
    if [[ -n "${!var:-}" ]]; then printf '%s' "${!var}"; return 0; fi
    [[ -f "$INFRA_ENV_SERVICES" ]] || return 0
    # shellcheck disable=SC1090
    ( set +u; source "$INFRA_ENV_SERVICES" 2>/dev/null; printf '%s' "${!var:-}" )
}

# Echo the full image reference. Parameters: $1=service, $2=version (optional;
# defaults to the explicit pin, then the built-in default).
infra_image() {
    local svc="$1" version="${2:-}"
    [[ -n "$version" ]] || version="$(infra_explicit_version "$svc")"
    [[ -n "$version" ]] || version="$(infra_default_version "$svc")"
    printf '%s:%s' "$(infra_repo "$svc")" "$version"
}

# Echo one environment variable of an existing container ("" if absent).
# Parameters: $1=container, $2=variable name
infra_container_env() {
    docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null \
        | sed -n "s/^${2}=//p" | head -n1 || true
}

infra_run_caddy() {
    docker run -d \
        --name caddy \
        --restart unless-stopped \
        --network homeserver \
        -p 80:80 \
        -p 443:443 \
        -v /opt/homeserver/configs/caddy/Caddyfile:/etc/caddy/Caddyfile:ro \
        -v /opt/homeserver/configs/caddy/data:/data \
        -v /opt/homeserver/configs/caddy/config:/config \
        -v /var/log/caddy:/var/log/caddy \
        -v /opt/homeserver/configs/caddy/pages:/srv/pages:ro \
        --health-cmd "curl -f http://localhost:80 || exit 1" \
        --health-interval 30s \
        --health-timeout 10s \
        --health-retries 3 \
        --health-start-period 30s \
        "$1"
}

# Pi-hole: if PIHOLE_WEBPASSWORD is set it is passed as WEBPASSWORD (via the
# environment, never on the command line). Unset = keep the persisted password.
infra_run_pihole() {
    local pw_flag=()
    [[ -n "${PIHOLE_WEBPASSWORD:-}" ]] && pw_flag=(-e WEBPASSWORD)
    WEBPASSWORD="${PIHOLE_WEBPASSWORD:-}" docker run -d \
        --name pihole \
        --restart unless-stopped \
        --network host \
        -e TZ="America/New_York" \
        "${pw_flag[@]+"${pw_flag[@]}"}" \
        -e DNSMASQ_LISTENING="all" \
        -e DNS1="8.8.8.8" \
        -e DNS2="1.1.1.1" \
        -e FTLCONF_webserver_api=1 \
        -e FTLCONF_webserver_port=8888 \
        -v /opt/homeserver/configs/pihole/etc-pihole:/etc/pihole \
        -v /opt/homeserver/configs/pihole/etc-dnsmasq.d:/etc/dnsmasq.d \
        --health-cmd "dig @127.0.0.1 google.com || exit 1" \
        --health-interval 30s \
        --health-timeout 10s \
        --health-retries 3 \
        --health-start-period 60s \
        "$1"
}

infra_run_netdata() {
    docker run -d \
        --name netdata \
        --restart unless-stopped \
        --network homeserver \
        -p 19999:19999 \
        --cap-add SYS_PTRACE \
        --security-opt apparmor=unconfined \
        -v /proc:/host/proc:ro \
        -v /sys:/host/sys:ro \
        -v /var/run/docker.sock:/var/run/docker.sock:ro \
        -v /opt/homeserver/configs/netdata:/etc/netdata \
        "$1"
}

# Create the container for a service. Parameters: $1=service, $2=image
# (optional; defaults to infra_image). The caller removes any old container first.
infra_run() {
    local svc="$1" image="${2:-}"
    [[ -n "$image" ]] || image="$(infra_image "$svc")"
    case "$svc" in
        caddy)   infra_run_caddy "$image" ;;
        pihole)  infra_run_pihole "$image" ;;
        netdata) infra_run_netdata "$image" ;;
        *) return 1 ;;
    esac
}
