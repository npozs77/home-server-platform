#!/usr/bin/env bash
# CI_SAFE=true
# Test Suite: Infra Service Updater + image pinning
# Purpose: Structural + behavioural checks for the docker-run infra update path
#   (caddy, pihole, netdata) and for the pinned-image configuration of core services:
#   scripts/operations/update-infra-service.sh, utils/infra-containers.sh,
#   scripts/backup/backup-jellyfin.sh, the Phase 2/3 deploy tasks and services.env.example.
#   Docker- and root-free: no containers are touched.
# Usage: bash tests/test_infra_service_update.sh

set -uo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
PASSED=0; FAILED=0
pass() { echo -e "${GREEN}✓ PASS${NC}: $1"; PASSED=$((PASSED + 1)); }
fail() { echo -e "${RED}✗ FAIL${NC}: $1"; FAILED=$((FAILED + 1)); }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Size limits: single source of truth
source "${REPO_ROOT}/scripts/operations/utils/governance-limits.sh"
UPDATER="${REPO_ROOT}/scripts/operations/update-infra-service.sh"
LIB="${REPO_ROOT}/scripts/operations/utils/infra-containers.sh"
JF_BACKUP="${REPO_ROOT}/scripts/backup/backup-jellyfin.sh"
ENV_EXAMPLE="${REPO_ROOT}/configs/services.env.example"
TASKS="${REPO_ROOT}/scripts/deploy/tasks"

echo "========================================"
echo "Infra Service Updater + Image Pinning Test Suite"
echo "========================================"

# --- existence, shebang, safety, syntax, LOC ---
for f in "$UPDATER" "$LIB" "$JF_BACKUP"; do
    name=$(basename "$f")
    [[ -f "$f" ]] && pass "${name} exists" || { fail "${name} exists"; continue; }
    [[ -x "$f" ]] && pass "${name} is executable" || fail "${name} is executable"
    [[ "$(head -n1 "$f")" == "#!/bin/bash" ]] && pass "${name} has bash shebang" || fail "${name} shebang"
    head -n 15 "$f" | grep -q 'set -euo pipefail' && pass "${name} set -euo pipefail" || fail "${name} safety flags"
    bash -n "$f" 2>/dev/null && pass "${name} valid syntax" || fail "${name} syntax"
    loc=$(wc -l < "$f"); lim=$LOC_LIMIT_OPS; [[ "$f" == "$LIB" ]] && lim=$LOC_LIMIT_UTIL
    case "$(loc_check "$loc" "$lim")" in
        ok)   pass "${name} ${loc} LOC (limit ${lim})" ;;
        warn) echo "⚠ WARN: ${name} ${loc} LOC exceeds advisory limit ${lim}" ;;
        *)    fail "${name} ${loc} LOC exceeds ceiling (${lim} x ${LOC_HARD_FACTOR})" ;;
    esac
done

# --- lib: source guard + expected functions ---
grep -q 'INFRA_CONTAINERS_LOADED' "$LIB" && pass "lib has idempotent source guard" || fail "lib missing source guard"
for fn in infra_known infra_pin_var infra_repo infra_default_version infra_explicit_version \
          infra_image infra_container_env infra_run infra_run_caddy infra_run_pihole infra_run_netdata; do
    grep -qE "^${fn}\(\)" "$LIB" && pass "lib defines ${fn}()" || fail "lib missing ${fn}()"
done

# --- lib: behaviour (bash, temp repo dir; no docker) ---
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "${TMP}/configs"
lib_eval() { INFRA_REPO_DIR="$TMP" bash -c "source '$LIB'; $1" 2>&1; }

[[ "$(lib_eval 'infra_image caddy')"   == "caddy:2.11.9-alpine" ]]          && pass "caddy default image" || fail "caddy default image"
[[ "$(lib_eval 'infra_image pihole')"  == "pihole/pihole:2026.10.1" ]]      && pass "pihole default image" || fail "pihole default image"
[[ "$(lib_eval 'infra_image netdata')" == "netdata/netdata:v2.12.3" ]]      && pass "netdata default image" || fail "netdata default image"
printf 'CADDY_VERSION="2.12.0-alpine"\nPIHOLE_VERSION="2026.11.0"\n' > "${TMP}/configs/services.env"
[[ "$(lib_eval 'infra_image caddy')"   == "caddy:2.12.0-alpine" ]]          && pass "services.env pin overrides default (caddy)" || fail "caddy pin override"
[[ "$(lib_eval 'infra_image pihole')"  == "pihole/pihole:2026.11.0" ]]      && pass "services.env pin overrides default (pihole)" || fail "pihole pin override"
[[ "$(lib_eval 'infra_image netdata')" == "netdata/netdata:v2.12.3" ]]      && pass "unpinned service falls back to default" || fail "netdata fallback"
[[ -z "$(lib_eval 'infra_explicit_version netdata')" ]]                     && pass "explicit version empty when not pinned" || fail "explicit version for unpinned"
[[ "$(lib_eval 'infra_explicit_version caddy')" == "2.12.0-alpine" ]]       && pass "explicit version read from services.env" || fail "explicit version read"
[[ "$(lib_eval 'infra_pin_var pihole')" == "PIHOLE_VERSION" ]]              && pass "pin variable naming" || fail "pin variable naming"
lib_eval 'infra_known wiki' >/dev/null && fail "wiki must not be infra" || pass "compose services are not infra"
[[ "$(lib_eval 'infra_image caddy 9.9.9')" == "caddy:9.9.9" ]]              && pass "explicit version argument wins" || fail "explicit version arg"

# Pi-hole password goes via the environment, never on the docker command line.
grep -qE -- '-e WEBPASSWORD=' "$LIB" && fail "lib puts WEBPASSWORD value on the command line" || pass "WEBPASSWORD not passed as a command-line value"
cap="$(INFRA_REPO_DIR="$TMP" bash -c "source '$LIB'; docker() { echo \"[\${WEBPASSWORD:-}] \$*\"; }; PIHOLE_WEBPASSWORD=s3cret infra_run pihole" 2>&1)"
{ echo "$cap" | grep -q '^\[s3cret\]' && ! echo "$cap" | grep -q 's3cret.*s3cret'; } \
    && pass "pihole password reaches docker via env only" || fail "pihole password handling: $cap"
cap="$(INFRA_REPO_DIR="$TMP" bash -c "source '$LIB'; docker() { echo \"\$*\"; }; infra_run pihole" 2>&1)"
echo "$cap" | grep -q 'WEBPASSWORD' && fail "pihole without password still sets WEBPASSWORD" || pass "pihole without password omits WEBPASSWORD (keeps persisted)"
cap="$(INFRA_REPO_DIR="$TMP" bash -c "source '$LIB'; docker() { echo \"\$*\"; }; infra_run caddy sha256:abc123" 2>&1)"
echo "$cap" | grep -q 'sha256:abc123$' && pass "infra_run accepts an image id (rollback path)" || fail "infra_run image override"

# --- updater: behaviour (no docker needed up to the pin check) ---
out=$(INFRA_REPO_DIR="$TMP" bash "$UPDATER" 2>&1); rc=$?
[[ $rc -eq 2 ]] && echo "$out" | grep -q "Usage:" && pass "no-arg → usage + exit 2" || fail "no-arg handling (rc=$rc)"
out=$(INFRA_REPO_DIR="$TMP" bash "$UPDATER" wiki 2>&1); rc=$?
[[ $rc -eq 2 ]] && echo "$out" | grep -q "update-core-service.sh" && pass "compose service rejected, points to update-core-service.sh" || fail "wiki rejection (rc=$rc)"
out=$(INFRA_REPO_DIR="$TMP" bash "$UPDATER" bogus 2>&1); rc=$?
[[ $rc -eq 2 ]] && pass "unknown service → exit 2" || fail "unknown service (rc=$rc)"
out=$(INFRA_REPO_DIR="$TMP" bash "$UPDATER" caddy --bogus-flag 2>&1); rc=$?
[[ $rc -eq 2 ]] && pass "unknown flag → exit 2" || fail "unknown flag (rc=$rc)"
out=$(INFRA_REPO_DIR="$TMP" bash "$UPDATER" netdata --dry-run 2>&1); rc=$?
[[ $rc -eq 3 ]] && echo "$out" | grep -q "NETDATA_VERSION is not set" && pass "missing pin → exit 3 naming NETDATA_VERSION" || fail "missing pin handling (rc=$rc): $out"

# --- updater: safety ordering ---
pull_l=$(grep -n 'docker pull' "$UPDATER" | head -1 | cut -d: -f1)
rm_l=$(grep -n 'docker rm -f "\$SERVICE"' "$UPDATER" | head -1 | cut -d: -f1)
[[ -n "$pull_l" && -n "$rm_l" && "$pull_l" -lt "$rm_l" ]] && pass "image is pulled before the old container is removed (${pull_l} < ${rm_l})" || fail "pull must precede remove"
grep -q 'ROLLED BACK' "$UPDATER" && grep -q 'PREV_ID' "$UPDATER" && pass "updater rolls back to the previous image on failure" || fail "updater rollback missing"
grep -q 'csu_wait_healthy' "$UPDATER" && pass "updater waits for healthy" || fail "updater health wait missing"
grep -q 'infra_container_env pihole WEBPASSWORD' "$UPDATER" && pass "pihole update reuses running container's password" || fail "pihole password reuse missing"

# --- deploy tasks use the shared definition and no floating tags ---
for t in task-ph2-05-deploy-caddy task-ph2-07-deploy-pihole task-ph2-12-deploy-netdata; do
    f="${TASKS}/${t}.sh"
    grep -q 'infra-containers.sh' "$f" && grep -qE '^(PIHOLE_WEBPASSWORD="\$PIHOLE_PASSWORD" )?infra_run ' "$f" \
        && pass "${t} uses infra_run from infra-containers.sh" || fail "${t} does not use the shared infra_run"
    grep -qE '^docker run' "$f" && fail "${t} still has an inline docker run" || pass "${t} has no inline docker run"
    grep -qE ':latest|caddy:alpine' "$f" && fail "${t} references a floating tag" || pass "${t} has no floating tag"
    bash -n "$f" 2>/dev/null && pass "${t} valid syntax" || fail "${t} syntax"
done
grep -qE 'infra_image pihole' "${TASKS}/task-ph2-07-deploy-pihole.sh" && pass "pihole task logs the pinned image" || fail "pihole task image log"

# --- pins in services.env.example match the lib defaults, none floating ---
for pair in "CADDY_VERSION:caddy" "PIHOLE_VERSION:pihole" "NETDATA_VERSION:netdata"; do
    var="${pair%%:*}"; svc="${pair##*:}"
    ex=$(grep -E "^${var}=" "$ENV_EXAMPLE" | head -1 | sed -E 's/^[^=]+="([^"]*)".*/\1/')
    def=$(lib_eval "infra_default_version ${svc}")
    [[ -n "$ex" && "$ex" == "$def" ]] && pass "${var} in services.env.example (${ex}) matches lib default" || fail "${var} example='${ex}' vs lib default='${def}'"
    [[ "$ex" != "latest" ]] || fail "${var} must not be latest"
done
jf=$(grep -E '^JELLYFIN_VERSION=' "$ENV_EXAMPLE" | head -1 | sed -E 's/^[^=]+="([^"]*)".*/\1/')
[[ -n "$jf" && "$jf" != "latest" ]] && pass "JELLYFIN_VERSION pinned in services.env.example (${jf})" || fail "JELLYFIN_VERSION missing or floating"

# --- services.yaml catalog mirrors the defaults ---
rm -f "${TMP}/configs/services.env"   # compare against the built-in defaults, not the earlier test pins
CAT="${TASKS}/task-ph2-04-create-services-yaml.sh"
grep -q "image: $(lib_eval 'infra_image caddy')" "$CAT"   && pass "services.yaml catalog: caddy image matches default"   || fail "catalog caddy image"
grep -q "image: $(lib_eval 'infra_image pihole')" "$CAT"  && pass "services.yaml catalog: pihole image matches default"  || fail "catalog pihole image"
grep -q "image: $(lib_eval 'infra_image netdata')" "$CAT" && pass "services.yaml catalog: netdata image matches default" || fail "catalog netdata image"

# --- Jellyfin: pinned in both compose sources, compose-resolved at runtime ---
grep -q 'jellyfin/jellyfin:${JELLYFIN_VERSION' "${REPO_ROOT}/configs/docker-compose/jellyfin.yml.example" \
    && pass "jellyfin.yml.example uses \${JELLYFIN_VERSION}" || fail "jellyfin.yml.example not pinned"
grep -q 'jellyfin/jellyfin:\\${JELLYFIN_VERSION' "${TASKS}/task-ph3-10-create-jellyfin-compose.sh" \
    && pass "task-ph3-10 writes an escaped \${JELLYFIN_VERSION} (resolved by compose at runtime)" || fail "task-ph3-10 not pinned/escaped"
grep -q 'jellyfin/jellyfin:latest' "${TASKS}/task-ph3-10-create-jellyfin-compose.sh" "${REPO_ROOT}/configs/docker-compose/jellyfin.yml.example" \
    && fail "jellyfin still on :latest" || pass "no :latest for jellyfin in repo templates"

# --- core updater: jellyfin backup wired, infra rejected with pointer ---
CORE="${REPO_ROOT}/scripts/operations/update-core-service.sh"
grep -q 'backup-jellyfin.sh' "$CORE" && pass "update-core-service: jellyfin wired to backup-jellyfin.sh" || fail "jellyfin backup not wired"
grep -q 'update-infra-service.sh' "$CORE" && pass "update-core-service: infra rejection points to update-infra-service.sh" || fail "infra pointer missing"

# --- jellyfin backup script: safety properties ---
grep -q 'trap restart_if_needed EXIT' "$JF_BACKUP" && pass "backup-jellyfin always restarts jellyfin (EXIT trap)" || fail "no restart trap"
grep -q 'mountpoint -q' "$JF_BACKUP" && pass "backup-jellyfin checks the backup mount" || fail "no mount guard"
out=$(bash "$JF_BACKUP" --dry-run 2>&1); rc=$?
[[ $rc -eq 3 || $rc -eq 2 || $rc -eq 0 ]] && pass "backup-jellyfin --dry-run exits cleanly without a server (rc=${rc})" || fail "backup-jellyfin dry-run rc=${rc}: $out"

# --- backup-jellyfin.sh: behaviour with a fake docker/mountpoint and temp dirs ---
FB="${TMP}/fakebin"; mkdir -p "$FB" "${TMP}/cfg" "${TMP}/bak"
printf '#!/bin/bash\necho "docker $*" >> "%s/docker.log"\n[[ "$1" == "inspect" ]] && echo true\nexit 0\n' "$TMP" > "$FB/docker"
printf '#!/bin/bash\nexit 0\n' > "$FB/mountpoint"
chmod +x "$FB/docker" "$FB/mountpoint"
echo "library-v1" > "${TMP}/cfg/library.db"; echo "stable" > "${TMP}/cfg/stable.xml"
jf_run() { PATH="$FB:$PATH" JELLYFIN_CONFIG_DIR="${TMP}/cfg" BACKUP_MOUNT="${TMP}/bak" JELLYFIN_BACKUP_KEEP=2 bash "$JF_BACKUP" 2>&1; }

: > "${TMP}/docker.log"
out=$(jf_run); rc=$?
[[ $rc -eq 0 ]] && pass "backup-jellyfin run 1 succeeds" || fail "run 1 rc=${rc}: $out"
snap1=$(find "${TMP}/bak/jellyfin" -maxdepth 1 -type d -name 'config-*' | sort | head -1)
[[ -f "${snap1}/library.db" ]] && pass "snapshot contains the config files" || fail "snapshot missing files"
stop_l=$(grep -n 'docker stop jellyfin' "${TMP}/docker.log" | head -1 | cut -d: -f1)
start_l=$(grep -n 'docker start jellyfin' "${TMP}/docker.log" | head -1 | cut -d: -f1)
[[ -n "$stop_l" && -n "$start_l" && "$stop_l" -lt "$start_l" ]] && pass "jellyfin is stopped, then restarted" || fail "stop/start order: $(cat "${TMP}/docker.log")"

sleep 1; echo "library-v2" > "${TMP}/cfg/library.db"; jf_run >/dev/null
snap2=$(find "${TMP}/bak/jellyfin" -maxdepth 1 -type d -name 'config-*' | sort | tail -1)
[[ "$snap1" != "$snap2" ]] && pass "second run creates a new dated snapshot" || fail "no second snapshot"
[[ "$(cat "${snap1}/library.db")" == "library-v1" && "$(cat "${snap2}/library.db")" == "library-v2" ]] \
    && pass "snapshots keep their own version of a changed file" || fail "snapshot content wrong"
i1=$(ls -i "${snap1}/stable.xml" | awk '{print $1}'); i2=$(ls -i "${snap2}/stable.xml" | awk '{print $1}')
[[ "$i1" == "$i2" ]] && pass "unchanged files are hard-linked between snapshots" || fail "no hard link (inodes $i1 vs $i2)"

sleep 1; jf_run >/dev/null
n=$(find "${TMP}/bak/jellyfin" -maxdepth 1 -type d -name 'config-*' | wc -l | tr -d ' ')
[[ "$n" -eq 2 ]] && pass "retention prunes to JELLYFIN_BACKUP_KEEP (2)" || fail "retention kept ${n} snapshots"
[[ ! -d "$snap1" ]] && pass "oldest snapshot was the one pruned" || fail "wrong snapshot pruned"

# rsync failure: no partial snapshot left behind and jellyfin is still restarted
printf '#!/bin/bash\nexit 23\n' > "$FB/rsync"; chmod +x "$FB/rsync"
: > "${TMP}/docker.log"; before=$(find "${TMP}/bak/jellyfin" -maxdepth 1 -type d -name 'config-*' | wc -l | tr -d ' ')
sleep 1; out=$(jf_run); rc=$?
after=$(find "${TMP}/bak/jellyfin" -maxdepth 1 -type d -name 'config-*' | wc -l | tr -d ' ')
[[ $rc -eq 1 ]] && pass "rsync failure → exit 1" || fail "rsync failure rc=${rc}"
[[ "$before" -eq "$after" ]] && pass "failed run leaves no partial snapshot" || fail "partial snapshot kept (${before}→${after})"
grep -q 'docker start jellyfin' "${TMP}/docker.log" && pass "jellyfin restarted even though the copy failed" || fail "jellyfin left stopped after failure"
rm -f "$FB/rsync"

# interrupted run: its leftover is not a snapshot and is cleared by the next run
stale="${TMP}/bak/jellyfin/.partial-config-99999999_999999"; mkdir -p "$stale"
sleep 1; out=$(jf_run); rc=$?
n=$(find "${TMP}/bak/jellyfin" -maxdepth 1 -type d -name 'config-*' | wc -l | tr -d ' ')
[[ $rc -eq 0 && "$n" -eq 2 && ! -d "$stale" ]] && pass "leftover partial copy is cleared and not counted" || fail "partial handling rc=${rc} snapshots=${n}"

# restart failure: reported, not swallowed; the finished snapshot is kept
printf '#!/bin/bash\n[[ "$1" == "inspect" ]] && echo true\n[[ "$1" == "start" ]] && exit 1\nexit 0\n' > "$FB/docker"
sleep 1; out=$(jf_run); rc=$?
[[ $rc -eq 1 ]] && pass "failed restart → exit 1" || fail "failed restart rc=${rc}"
grep -q 'Failed to restart jellyfin' <<< "$out" && pass "failed restart is logged" || fail "failed restart not logged: $out"
newest=$(find "${TMP}/bak/jellyfin" -maxdepth 1 -type d -name 'config-*' | sort | tail -1)
[[ -f "${newest}/library.db" ]] && pass "snapshot is kept when only the restart fails" || fail "snapshot missing after restart failure"

# --- Phase 3 deploy task resolves the pin ---
grep -q -- '--env-file' "${TASKS}/task-ph3-11-deploy-jellyfin.sh" && ! grep -qE '^[[:space:]]*docker compose -f' "${TASKS}/task-ph3-11-deploy-jellyfin.sh" \
    && pass "task-ph3-11 runs compose with the env files" || fail "task-ph3-11 ignores JELLYFIN_VERSION"

# --- Makefile target ---
grep -q '^update-infra:' "${REPO_ROOT}/Makefile" && pass "Makefile has update-infra target" || fail "Makefile missing update-infra"

echo ""
echo "========================================"
echo "$((PASSED + FAILED)) checks — ${PASSED} passed, ${FAILED} failed"
echo "========================================"
[[ $FAILED -eq 0 ]] && exit 0 || exit 1
