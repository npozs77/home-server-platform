#!/bin/bash
# Task: Deploy Netdata monitoring container
# Phase: 2 (Infrastructure)
# Number: 12
# Prerequisites:
#   - Phase 1 complete
#   - Docker installed
# Parameters:
#   --dry-run: Validate without making changes
# Exit Codes:
#   0 = Success
#   1 = Failure
# Environment Variables Required:
#   None
# Environment Variables Optional:
#   NETDATA_VERSION (image pin; default from infra-containers.sh)

set -euo pipefail
# Root check
if [[ $EUID -ne 0 ]]; then
    echo "Error: This script must be run as root (use sudo)" >&2
    exit 1
fi

# Source utilities (absolute paths)
source /opt/homeserver/scripts/operations/utils/output-utils.sh
source /opt/homeserver/scripts/operations/utils/infra-containers.sh

# Parse parameters
DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true

# Execute task
if [[ "$DRY_RUN" == true ]]; then
    print_info "[DRY-RUN] Would deploy Netdata container"
    exit 0
fi

# Create Netdata config directory
mkdir -p /opt/homeserver/configs/netdata

# Check if Netdata already running
if grep -q netdata <<<"$(docker ps)"; then
    print_info "Netdata is already running"
    exit 0
fi

if grep -q netdata <<<"$(docker ps -a)"; then
    print_info "Starting existing Netdata container..."
    docker start netdata
    sleep 5
    if grep -q netdata <<<"$(docker ps)"; then
        print_success "Netdata is running"
        exit 0
    fi
fi

# Deploy Netdata container
print_info "Deploying Netdata container ($(infra_image netdata))..."
# Image + run definition come from infra-containers.sh (pin: NETDATA_VERSION in services.env)
infra_run netdata

print_success "Netdata container deployed"
sleep 10

if ! grep -q netdata <<<"$(docker ps)"; then
    print_error "Netdata failed to start"
    docker logs netdata
    exit 1
fi

print_success "Netdata is running"

# Export live config to bind-mount so configs are persisted on host
# Netdata starts with compiled-in defaults at /usr/lib/netdata/conf.d/
# The bind-mount at /etc/netdata is initially empty — export the running
# config and notification settings so they survive container recreation
# and get captured by the overnight rsync backup.
print_info "Exporting live Netdata config to host bind-mount..."

# Export the running netdata.conf (full config with all defaults)
docker exec netdata curl -s -o /etc/netdata/netdata.conf http://localhost:19999/netdata.conf
if [[ -s /opt/homeserver/configs/netdata/netdata.conf ]]; then
    print_success "Exported netdata.conf"
else
    print_warning "netdata.conf export may have failed — check manually"
fi

# Export health alarm notification config (needed for email alerting)
docker cp netdata:/usr/lib/netdata/conf.d/health_alarm_notify.conf \
    /opt/homeserver/configs/netdata/health_alarm_notify.conf
if [[ -s /opt/homeserver/configs/netdata/health_alarm_notify.conf ]]; then
    print_success "Exported health_alarm_notify.conf"
else
    print_warning "health_alarm_notify.conf export may have failed — check manually"
fi

print_info "Access at http://localhost:19999"
print_success "Task complete"
exit 0
