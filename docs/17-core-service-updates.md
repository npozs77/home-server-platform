# Core Service Updates — Reference

Update a **core platform** container to a newer image. Two mechanisms, matching how the
containers are deployed:

| Mechanism | Scripts | Services | Make |
|-----------|---------|----------|------|
| **Compose** services | `update-core-service.sh` + `utils/core-service-utils.sh` | Wiki.js, Immich, Ollama/Open WebUI, Jellyfin | `make update-core SERVICE=<name>` |
| **docker-run** infra | `update-infra-service.sh` + `utils/infra-containers.sh` | Caddy, Pi-hole, Netdata | `make update-infra SERVICE=<name>` |

Both accept `ARGS=--dry-run` (show what would happen, change nothing).

> Core services ≠ helper-managed services. Apps deployed via the docker service
> helper (e.g. vocabgen, musivault) are updated with
> `docker-service-helper.sh update <name>` — see `docs/16-docker-service-helper.md`.

## Image pins

Floating tags (`:latest`, `:alpine`) silently drift and cannot be rolled back by tag.
Containers whose upgrades can be disruptive are **pinned to an explicit version** in the
server's `services.env` (not in git — the repo carries `configs/services.env.example`).

| Service | Variable | Example (current) | Notes |
|---------|----------|-------------------|-------|
| Immich | `IMMICH_VERSION` | `v3.3.6` | `vN.N.N` form |
| Jellyfin | `JELLYFIN_VERSION` | `12.4` | Docker Hub tag form, **no** `v` |
| Caddy | `CADDY_VERSION` | `2.11.9-alpine` | |
| Pi-hole | `PIHOLE_VERSION` | `2026.10.1` | calendar-versioned image tag |
| Netdata | `NETDATA_VERSION` | `v2.12.3` | **with** `v` |
| Wiki.js | — | `:2` (floating) | stays on 2.x; 3.x is a migration, not an update |
| Ollama / Open WebUI | `OLLAMA_VERSION` / `OPENWEBUI_VERSION` | `latest` | not pinned |

**To change a version:** edit the variable in `services.env` on the server, then run the
matching `make update-…` command. The defaults used when a variable is unset (fresh
deployments) are `INFRA_DEFAULT_*` in `scripts/operations/utils/infra-containers.sh`
(infra) and the `:-` defaults in the compose templates (Jellyfin). Keep the example file
and those defaults in sync (`tests/test_infra_service_update.sh` checks this).

## Usage

```bash
# from the dev machine (ssh) or on the server (local) — same command:
make update-core  SERVICE=wiki                      # back up, pull, recreate, validate
make update-core  SERVICE=jellyfin ARGS=--dry-run   # show what would happen
make update-infra SERVICE=caddy                     # pull, recreate, validate (rolls back on failure)
make update-infra SERVICE=pihole ARGS=--dry-run

# or call the scripts directly on the server:
sudo bash /opt/homeserver/scripts/operations/update-core-service.sh wiki
sudo bash /opt/homeserver/scripts/operations/update-infra-service.sh netdata
```

## Compose services (`update-core-service.sh`)

| SERVICE | Compose file | Containers | Pre-update backup | Image pin |
|---------|--------------|------------|-------------------|-----------|
| `wiki` | `wiki.yml` | wiki-server, wiki-db | `backup-wiki-llm.sh` (pg_dump) | floating `ghcr.io/requarks/wiki:2` |
| `immich` | `immich.yml` | immich-server, -postgres, -redis, -ml | `backup-immich.sh` (pg_dump) | `IMMICH_VERSION` |
| `ollama` | `ollama.yml` | ollama, open-webui | `backup-wiki-llm.sh` (Open WebUI data) | `*_VERSION` (default `latest`) |
| `jellyfin` | `jellyfin.yml` | jellyfin | `backup-jellyfin.sh` (config snapshot) | `JELLYFIN_VERSION` |

Order: record current image(s) → **backup** (abort the update if it fails; `--no-backup`
to skip) → pull → recreate (`docker compose up -d`, changed containers only) → wait
(≤120 s each) for `healthy`/`running` → report. Sidecars such as `wiki-db` and
`immich-postgres` are left running; their data persists via bind mounts under
`/mnt/data/services/<svc>/`.

### Jellyfin 12.x — one-way upgrade

Moving from 10.11.x to 12.x (direct upgrades are supported) **includes database changes that
cannot be rolled back without restoring a full backup**. Before running
`make update-core SERVICE=jellyfin` to 12.x:

1. **Backup is automatic** — `backup-jellyfin.sh` stops Jellyfin briefly (SQLite is not safe
   to copy while running), snapshots `/mnt/data/services/jellyfin/config` to
   `/mnt/backup/jellyfin/config-<timestamp>/`, and restarts it. It also runs nightly from
   `backup-all.sh` (unchanged files are hard-linked; the newest 7 snapshots are kept, set
   `JELLYFIN_BACKUP_KEEP` in `services.env` to change). Run it by hand first if you want to
   verify: `sudo bash scripts/backup/backup-jellyfin.sh`.
2. **Remove non-built-in plugins** (Dashboard → Plugins) — re-add them afterwards.
3. After the update, **run a full library scan**: auto-resolved alternate versions are
   removed during migration and re-created by the scan (the first scan is slow; some titles
   may look newly added).
4. Behaviour changes to expect: old third-party clients using `/emby/*` routes stop working;
   subtitle settings are per library; library sort order may change; legacy authorization is
   disabled.
5. Rollback = restore the pre-update snapshot into `/mnt/data/services/jellyfin/config`,
   set `JELLYFIN_VERSION` back to the previous tag, and recreate.

## docker-run infra (`update-infra-service.sh`)

Caddy, Pi-hole and Netdata run via `docker run` (not compose). Their image pin **and**
`docker run` definition live in one place, `utils/infra-containers.sh`, used by both the
Phase 2 deploy tasks (first deploy) and the updater — so a recreated container always
matches a freshly deployed one. Config is in bind mounts under `/opt/homeserver/configs/`,
so it survives recreation (Caddy's TLS data is in `configs/caddy/data`).

What it does:

1. Requires an **explicit pin** (`CADDY_VERSION` / `PIHOLE_VERSION` / `NETDATA_VERSION`) in
   `services.env`; exits 3 with the line to add if missing.
2. Exits 0 if the container already runs the target image.
3. **Pulls first** — a failed pull leaves the running container untouched.
4. Removes the container and recreates it from the shared definition.
5. Waits for healthy (90 s; 180 s for Pi-hole).
6. **Rolls back automatically** to the previous image (by image id) if the new container is
   not healthy, then exits 1 — so a bad update does not leave DNS/proxy/monitoring down.

Notes:

- **Pi-hole:** LAN DNS is unavailable for roughly a minute while it restarts — update at a
  quiet time. The updater reuses the running container's password; no Proton Pass login needed.
- **Caddy:** a few seconds of downtime for all proxied sites.
- **Netdata:** monitoring gap of a few seconds; the exported config in `configs/netdata`
  is kept.
- The previous image stays on disk until `docker image prune`; its id is logged.

## One-time migration of an existing server

Servers deployed before pinning have floating containers (`caddy:alpine`, `…:latest`) and no
pin variables. Do this once:

```bash
# 1. Add the pins (values from configs/services.env.example) to the server's services.env
sudoedit /opt/homeserver/configs/services.env
#    CADDY_VERSION="2.11.9-alpine"   PIHOLE_VERSION="2026.10.1"
#    NETDATA_VERSION="v2.12.3"       JELLYFIN_VERSION="<see below>"

# 2. Infra (one at a time; check each before the next)
make update-infra SERVICE=netdata ARGS=--dry-run && make update-infra SERVICE=netdata
make update-infra SERVICE=caddy
make update-infra SERVICE=pihole        # LAN DNS blips ~1 min

# 3. Jellyfin: the live jellyfin.yml is a generated copy that still says :latest.
#    Point it at the variable, then update (after reading "Jellyfin 12.x" above):
sudo sed -i 's#jellyfin/jellyfin:latest#jellyfin/jellyfin:${JELLYFIN_VERSION:-12.4}#' \
    /opt/homeserver/configs/docker-compose/jellyfin.yml
make update-core SERVICE=jellyfin ARGS=--dry-run
make update-core SERVICE=jellyfin
```

For `JELLYFIN_VERSION`, set the version you currently run (e.g. `10.11.6`) to adopt pinning
without upgrading, or `12.4` to take the 12.x upgrade (see above — one-way).

## Rollback

- **Infra:** automatic on an unhealthy update. To go back deliberately: set the previous
  version in `services.env` and re-run `make update-infra SERVICE=<name>`.
- **Immich / Jellyfin:** set the previous version in `services.env` and re-run
  `make update-core`. Immich and Jellyfin database migrations may not be reversible — restore
  the pre-update backup (Immich: pg_dump on the DAS; Jellyfin: the config snapshot).
- **Floating tags** (wiki / ollama / open-webui): pin the compose `image:` to the previous
  known-good tag temporarily, recreate, then investigate. The pre-update backup on the DAS is
  the recovery point for stateful data.

## Troubleshooting

| Symptom | Check |
|---------|-------|
| `update-infra` exits 3 "…_VERSION is not set" | Add the pin to the server's `services.env` (the message prints the line) |
| `update-infra` "pull failed — left running unchanged" | Tag typo or no network; check the tag exists on Docker Hub (e.g. Caddy `2.11.9-alpine`, Netdata `v2.12.3`, Jellyfin `12.4`) |
| Update ended "ROLLED BACK" | New image unhealthy: `docker logs <name>`; fix config/tag, or wait for the next release |
| `update-core` aborts before pull | Pre-update backup failed — check the DAS mount / `backup-*.log`; fix, or `--no-backup` if you accept the risk |
| Jellyfin backup leaves Jellyfin stopped | It restarts via an EXIT trap even on failure; if not, `docker start jellyfin` and check `backup-*.log` |
| Container not healthy after `update-core` | `docker logs <container>` — app DBs migrate on startup, give it time |
| `unauthorized` on pull | Private image — the pulling context (root) must be logged into the registry |
| `update-core` says "docker-run infra" | Use `update-infra-service.sh` for caddy/pihole/netdata |

## NOT handled by design

- **Samba** (`dperson/samba`): the image is unmaintained (last published 2024) and cannot be
  updated by pulling; it needs migrating to a maintained image — a separate task.
- **Helper-managed services**: use `docker-service-helper.sh update`.
