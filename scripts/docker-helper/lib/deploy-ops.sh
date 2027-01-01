#!/bin/bash
set -euo pipefail

# Library: two-step deploy (deploy-ops.sh)
# 'render' writes a service's compose file aside, so a caller can check it before
# 'apply' installs that exact file. Neither removes a DNS record or Caddy entry.
# Dependencies: compose-gen.sh, service-ops.sh

[[ -n "${DEPLOY_OPS_LOADED:-}" ]] && return 0
readonly DEPLOY_OPS_LOADED=1

# render <service> <folder> [<services.yml>] — write <folder>/<service>/docker-compose.yml
# and <folder>/config.json (as compose resolves it). Both can hold secrets. Changes nothing else.
cmd_render() {
    shift
    local svc="${1:-}" out="${2:-}" cfg="${3:-$SERVICES_CONFIG}"
    [[ -n "$svc" && -d "$out" ]] || { print_error "Usage: docker-service-helper.sh render <service-name> <folder> [<services.yml>]"; return "$_SO_ERR_USAGE"; }
    read_service_definition "$svc"
    validate_service_definition "$svc"
    umask 077
    generate_compose_file "$svc" "$cfg" "$out" "$DATA_BASE" "${TIMEZONE:-UTC}" false
    docker compose -f "${out}/${svc}/docker-compose.yml" config --format json > "${out}/config.json"
}

# ensure_routes <service> — add the DNS record and Caddy entry only where missing
ensure_routes() {
    local svc="$1"
    [[ "$(yq -r ".services.${svc}.no_proxy // false" "$SERVICES_CONFIG")" == "true" ]] && return 0
    local subdomain; subdomain=$(yq -r ".services.${svc}.subdomain // \"${svc}\"" "$SERVICES_CONFIG")
    dns_record_exists "$subdomain" || add_dns_record "$subdomain"
    caddy_entry_exists "$svc" || add_caddy_entry "$svc" "$subdomain" "$(_so_field "$svc" "port")"
}

# apply <service> <compose file> — install a rendered file and recreate the service
cmd_apply() {
    shift
    local svc="${1:-}" file="${2:-}"
    [[ -n "$svc" && -f "$file" ]] || { print_error "Usage: docker-service-helper.sh apply <service-name> <compose file>"; return "$_SO_ERR_USAGE"; }
    read_service_definition "$svc"
    _so_log "APPLY ${svc}: Starting"
    ensure_routes "$svc"
    mkdir -p "${COMPOSE_DIR}/${svc}"
    cp "$file" "${COMPOSE_DIR}/${svc}/docker-compose.yml"
    docker compose -f "${COMPOSE_DIR}/${svc}/docker-compose.yml" up -d --force-recreate
    _so_log "APPLY ${svc}: Complete"
}
