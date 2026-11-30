# B1 — Build a personal cloud using Nextcloud

**Phase:** B (Applied) · **Module:** WM-02 · **Difficulty:** Medium · **Date:** 2026-11-27
**Target:** `nc-server` (VM1, 192.168.56.11) · **Status:** ✅ Done and verified
**Snapshots:** `B01-pre`, `B01-done`
**Approved download:** ≈606 MB compressed (Nextcloud 492 + MariaDB 99 + Redis 15)

> **Mapping note:** this brief numbers *automatic backups* as A8 and *Nginx reverse proxy* as B8.
> Earlier reports in this repo used different labels (A08 = reverse proxy, A10 = backups). The work
> exists and is verified; B8 will still be done as its own two-VM scenario, and this note keeps the
> numbering honest.

---

## 1. Objective

Run a real, database-backed personal cloud on a VM, reachable only from the lab network, with
accounts and permissions that can be demonstrated, and with a backup procedure that captures the
database and user data **consistently**.

## 2. Architecture

```
host / VM2 (192.168.56.0/24)
        │  http://192.168.56.11:8082
        ▼
   [ nextcloud-app-1 ]  nextcloud:apache, published 192.168.56.11:8082 -> 80
        │  internal compose network
        ├── [ nextcloud-db-1 ]     mariadb:11      volume db_data  (186 MB)
        └── [ nextcloud-redis-1 ]  redis:7-alpine  cache + file locking
        │
   volume nc_data (930 MB: app code + config + user data)
```

| Decision | Why |
|---|---|
| Docker Compose, not snap | reproducible file, explicit DB, visible volumes, matches A6 skills |
| `ports: "192.168.56.11:8082:80"` | binds to the **labnet IP only** — nothing on `0.0.0.0`, so no public exposure |
| MariaDB in a container | the brief asks for a separate database; also the B7 database topic |
| Redis | file locking + cache; without it Nextcloud warns and scales badly |
| named volumes | survive `docker compose down` and can be backed up independently |
| `depends_on: service_healthy` | app does not start against a half-initialised database |
| `.env` 600, gitignored | passwords generated with `openssl rand -base64 24`, never printed |

**Firewall note:** Docker inserts its own iptables rules ahead of UFW, so a UFW rule would not
reliably restrict a published container port (the A6 warning). The control used here is the
**bind address**: the listener only exists on `192.168.56.11`. UFW remains as-is (`22` labnet,
`80`), and port `8082` is not reachable from outside the lab subnet because no socket is bound there.

## 3. Deployment

```bash
# secrets (values never printed; stored in ./secrets.env, 600, gitignored)
NEXTCLOUD_DB_ROOT_PW, NEXTCLOUD_DB_PW, NEXTCLOUD_ADMIN_PW, NEXTCLOUD_USER_PW

# project on the VM
~/nextcloud/compose.yaml   (from configs/nextcloud/compose.yaml)
~/nextcloud/.env           (600)

cd ~/nextcloud && docker compose up -d
```

Result:

```
NAME                STATUS                     PORTS
nextcloud-app-1     Up                         192.168.56.11:8082->80/tcp
nextcloud-db-1      Up (healthy)               3306/tcp
nextcloud-redis-1   Up (healthy)               6379/tcp
```

First boot took ~30 s to create the schema and admin account; `/status.php` reported
`"installed":true` with **Nextcloud 35.0.3** (`35.0.3.2`).

## 4. Verification

| Check | Command / method | Result |
|---|---|---|
| Service state | `curl /status.php` | `installed:true`, `maintenance:false`, 35.0.3 |
| Login page | `curl -L /` | **200**, 18 175 bytes, Nextcloud title |
| WebDAV upload | `curl -u labadmin -T probe.txt …/files/labadmin/probe.txt` | **201 Created** |
| WebDAV download | `curl -u labadmin …/probe.txt` | **200**, byte-identical (`cmp`), 35 bytes |
| Directory listing | `PROPFIND Depth: 1` | `probe.txt` present |
| Access from VM2 | `ssh storage 'curl …/status.php'` | `installed:true` — labnet path works |
| Delete | `DELETE …/probe.txt` | **204** |
| App health | `php occ status` | `installed:true`, `maintenance:false`, `needsDbUpgrade:false` |
| Disk | `df -h /` | 9.4 G used of 40 G (26 %), 28 G free |

### Accounts and permissions

| Step | Result |
|---|---|
| `occ group:add labcloud` | group created |
| `occ user:add -g labcloud labuser` (password via **stdin**, not argv) | account created, added to group |
| `labuser` uploads `own.txt` | **201** |
| `labuser` reads `labadmin/private.txt` | **404** — isolation holds |
| `occ group:list` | `admin: labadmin`, `labcloud: labuser` |

## 5. Consistent backup

Maintenance mode is what makes the pair consistent: writes pause, the dump and the data archive are
taken against the same logical state, then mode is turned off.

```bash
cd ~/nextcloud
docker compose exec -T -u www-data app php occ maintenance:mode --on
docker compose exec -T db sh -c \
  'exec mariadb-dump --single-transaction --quick --routines --triggers -u root -p"$MARIADB_ROOT_PASSWORD" nextcloud' \
  | gzip > /var/backups/lab/nextcloud-db-$TS.sql.gz
docker run --rm --entrypoint tar -v nextcloud_nc_data:/data:ro -v /var/backups/lab:/backup \
  nextcloud:apache czf /backup/nextcloud-data-$TS.tar.gz -C /data config data custom_apps themes
docker compose exec -T -u www-data app php occ maintenance:mode --off
```

| Artifact | Size | Verification |
|---|---|---|
| `nextcloud-db-…sql.gz` | 240 KB | `gzip -t` OK, **139** `CREATE TABLE`, includes `oc_users` and `oc_filecache` |
| `nextcloud-data-…tar.gz` | 61 MB | 119 entries, contains `config/config.php` and `data/labadmin/` |

**Scope choice:** only `config/`, `data/`, `custom_apps/` and `themes/` are archived. The first
attempt archived the entire 930 MB volume and produced a **327 MB** file, of which 529 MB of `apps/`
and 158 MB of `core/` are reproducible from the image. Backing up what cannot be rebuilt is the
difference between a backup and a copy.

Storage plan: 28 GB free after deployment; the data volume is 64 MB of actual user data today.
Growth will be watched by B6, and B2/B7 add shared storage and a separate DB host if needed.

## 6. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | `sh: 1: exec: mysqldump: not found`, 20-byte dump | MariaDB 11 images no longer ship the `mysqldump` name | used `mariadb-dump`; dump then contained 139 tables (`ISSUES.md` #18) |
| 2 | Data archive was 327 MB | tarred the whole volume including 529 MB `apps/` and 158 MB `core/` | limited to `config data custom_apps themes` → 61 MB |
| 3 | Backup script stopped before cleanup, exit 141 | `tar -tzf … \| grep -m3` closed the pipe (SIGPIPE) under `set -o pipefail` | reran cleanup separately; avoid `grep -m` as the last stage of a pipeline in `set -e` scripts |
| 4 | `GET /` returned 302 with 0 bytes | Nextcloud redirects `/` to `/login` | followed with `curl -L`; 200 and the login page confirmed |
| 5 | Host memory dropped to ~2.3 GiB available | app + DB + Redis resident ≈ 700 MB–1 GB | accepted for the lab; monitor with `free -h`, stop the stack when not needed |

## 7. Rollback

```bash
cd ~/nextcloud && docker compose down          # keeps volumes and data
docker compose down -v                          # DESTROYS nc_data + db_data (asks first!)
scripts/lab.sh snap-restore nc B01-pre
```

The `.env` and `secrets.env` are the only things that cannot be regenerated from the snapshot —
`secrets.env` lives on the host and is gitignored.

## 8. What I learned

"Installed" and "working" are different proofs. The page loading proved PHP and the web server;
`status.php` proved the database schema; a WebDAV **upload and read-back with `cmp`** proved storage
and permissions; and `labuser` receiving **404** for the admin's file proved the permission model
rather than assuming it. The backup taught the sharper lesson: the first archive was 327 MB and
looked impressive, but most of it was application code that the image can recreate — the 61 MB
archive of `config` + `data` is the one that matters. And consistency needed a mechanism, not hope:
maintenance mode around the dump and the tar is what makes the two artifacts describe the same
moment. Finally, binding the container to `192.168.56.11` was a better security control than a
firewall rule, because it removes the socket instead of filtering packets Docker can bypass.
