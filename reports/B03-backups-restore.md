# B3 — Automated backups and tested restoration

**Phase:** B (Applied) · **Module:** WM-02 · **Difficulty:** Easy (in practice: medium)
**Date:** 2026-11-27
**Targets:** `nc-server` (192.168.56.11), `storage-server` (192.168.56.12), Pop!\_OS host
**Status:** ✅ Done and verified
**Snapshots:** `B03-pre`, `B03-done` on both VMs

> A backup is not proven until a restore has been tested. This task found two defects that only a
> restore could reveal — see §7.

> **Follow-up:** the three practical warnings from this task were closed in
> `reports/B03-WARNINGS.md` (rsync-staged share backup, hourly host pull, scratch cleanup).

---

## 1. Objective

Back up everything that cannot be rebuilt, on a schedule, keep a copy off the machine, restore it
into a **separate** target, and prove the restored bytes match the originals.

## 2. What is backed up (and what is not)

### `nc-server` — one archive per run

| Path in archive | Source | Why |
|---|---|---|
| `var/www/labsite` | static site | authored content |
| `etc/nginx/nginx.conf`, `etc/nginx/sites-available` | web server | site/proxy config |
| `etc/ssh/sshd_config.d` | SSH hardening drop-ins | would be lost on rebuild |
| `etc/ufw/user.rules` | firewall | rule set is hand-built |
| `home/labadmin/docker-labsite` | container build context | not in git |
| `nextcloud/db.sql.gz` | `mariadb-dump` from the DB container | all Nextcloud metadata |
| `nextcloud/volume/{config,data,custom_apps,themes}` | `nextcloud_nc_data` volume | user files, config, installed apps, theme |
| `manifest.txt` | generated | time, version, table/file counts, sizes |

**Deliberately excluded:** `nextcloud/volume/apps`, `core`, `3rdparty`, `dist`, `lib` — 800+ MB of
application code that the pinned image already provides. Beyond the archive, `/var/backups/lab`
also holds the B1 manual `nextcloud-db/data-20261127-055316` pair; the integrated archive supersedes
it, but it was left in place (no data deletion without confirmation).

### `storage-server` — one archive per run

| Path in archive | Why |
|---|---|
| `srv/labshare` | the actual shared data (NFS export) |
| `etc/exports.d` | export definition |
| `etc/ufw/user.rules` | NFS firewall rules |
| `etc/ssh/sshd_config.d` | SSH drop-ins |
| `etc/fstab` | mount configuration |

**Excluded:** the OS and packages (rebuildable), `/swapfile`.

### Scope decisions

| Decision | Reason |
|---|---|
| One archive, not a directory of files | one checksum, one file to copy, one thing to test |
| DB dump + volume read under **maintenance mode** | they must describe the same moment |
| Back up only `config data custom_apps themes` | 121 MB instead of ~1 GB; app code is reproducible |
| Host copy is the off-box copy | the VM disk dying must not take the backups with it |
| 7 daily on each VM, 3 on the host | a week of history on-box, three restore points off-box |
| Nightly at **02:30**, `Persistent=true` | quiet window; a missed run fires when the VM returns |

## 3. Schedule and layout

```
02:30  nc-server      systemd timer lab-backup.timer -> lab-backup.service
02:30  storage-server systemd timer lab-backup.timer -> lab-backup.service
03:15  host           user cron -> scripts/10-pull-backup.sh (both VMs)

nc-server:/var/backups/lab/lab-*.tar.gz        (7 newest, 700 root)
storage-server:/var/backups/lab/lab-*.tar.gz   (7 newest, 700 root)
host:~/.../backups/nc/      (3 newest + .sha256)
host:~/.../backups/storage/ (3 newest + .sha256)
```

`Persistent=true` means a VM that was off at 02:30 runs the backup when it boots;
`RandomizedDelaySec=300` spreads the two VMs' I/O.

## 4. Implementation

Scripts (repo → VM):

| Repo file | Installed as | VM |
|---|---|---|
| `configs/lab-backup.sh` | `/usr/local/sbin/lab-backup.sh` | nc-server |
| `configs/lab-backup-storage.sh` | `/usr/local/sbin/lab-backup.sh` | storage-server |
| `configs/lab-backup.service` / `.timer` | `/etc/systemd/system/` | both |
| `scripts/03-restore-test.sh` | `/usr/local/sbin/03-restore-test.sh` | nc-server |
| `scripts/10-pull-backup.sh` | run from the host / cron | host |

The Nextcloud part of `lab-backup.sh`, in order:

```bash
nc exec -T -u www-data app php occ maintenance:mode --on
nc exec -T db sh -c 'exec mariadb-dump --single-transaction --quick --routines \
  --triggers -u root -p"$MARIADB_ROOT_PASSWORD" nextcloud' | gzip > db.sql.gz
docker run --rm --entrypoint tar -v nextcloud_nc_data:/data:ro nextcloud:apache \
  -C /data -cf - config data custom_apps themes | tar -C volume -xf -
nc exec -T -u www-data app php occ maintenance:mode --off
# maintenance mode wrote 'maintenance' => true into config.php; refresh that file
docker run ... -C /data -cf - config/config.php | tar -C volume -xf -
```

An `EXIT` trap disables maintenance mode even if the dump or archive fails, so a broken run cannot
leave Nextcloud stuck in maintenance. If the app container is not running the script exits **3**
instead of silently producing a Nextcloud-less archive.

## 5. Run results

| | `nc-server` | `storage-server` |
|---|---|---|
| Archive | `lab-20261127-085845.tar.gz` | `lab-20261127-085905.tar.gz` |
| Size / entries | **121 MB** / 217 | 4 KB / 9 |
| sha256 sidecar | present, verified | present, verified |
| Duration (systemd) | **14 s** (08:58:45 → 08:58:59) | <1 s |
| Manifest | Nextcloud 35.0.3, **139** tables, **165** data files | — |

Host pull:

```
[nc] ok: lab-20261127-085845.tar.gz (121M, 217 entries)
[storage] ok: lab-20261127-085905.tar.gz (4.0K, 9 entries)
sha256sum -c  ->  OK for both
```

The 121 MB is real user data: since B1, `labuser` was created and Nextcloud seeded its own copy of
the manual/templates/photos (~60 MB). Only files the image cannot recreate are archived.

## 6. Restore tests and results

### 6.1 Separate directory + scratch database (`nc-server`)

`03-restore-test.sh` extracts the archive to `/var/tmp/restore-test`, loads the dump into the
scratch schema `nextcloud_restore`, and diffs the volume against a fresh read of the live volume.
It never touches live paths, the live DB, or the live volume.

| Check | Result |
|---|---|
| `var/www/labsite` | MATCH (`diff -r`) |
| `etc/nginx/sites-available` | MATCH (`diff -r`) |
| `etc/ssh/sshd_config.d` | MATCH (`diff -r`) |
| `home/labadmin/docker-labsite` | MATCH (`diff -r`) |
| `etc/nginx/nginx.conf` | MATCH (`cmp`) |
| `etc/ufw/user.rules` | MATCH (`cmp`) |
| DB tables | **139 = 139** |
| `oc_users` | 2 = 2 |
| `oc_accounts` | 2 = 2 |
| `oc_filecache` | 163 = 163 |
| `oc_storages` | 3 = 3 |
| `oc_mounts` | 2 = 2 |
| `labadmin` present | 1 = 1 |
| Nextcloud volume | MATCH (`diff -r`, 165 files) |

Timings: extract **0–1 s**, DB restore **3 s**, volume read + compare **~9 s**. End-to-end data
restore is therefore **under 15 s** for this data set, before any VM rebuild time.

`data/nextcloud.log` is excluded from the diff: every HTTP request appends to it, so it can never
match an archived copy. It is runtime log data, not user data.

### 6.2 Cross-VM restore from the host copy

The point of this test is that the **off-box** copy is restorable on a different machine:

```
host backups/nc/lab-20261127-085845.tar.gz
  sha256 69df8e9623fabfd5e13d1fd26b73b647124cc25e7e7b92a87d0b73e2ea6f96de
  -> scp to storage-server -> /var/tmp/restore-from-vm1
```

| Check | Result |
|---|---|
| Host checksum == VM2 checksum | ✅ identical |
| Files extracted on VM2 | 176 |
| sha256 manifest vs VM1 restored tree | ✅ **identical, 176 files** |
| metadata manifest (`mode uid gid size`) vs VM1 | ✅ **identical, 176 entries** |

So the archive that leaves the VM is byte-for-byte and metadata-for-metadata identical when
restored elsewhere.

### 6.3 `storage-server` archive restore

Extracted to `/var/tmp/restore-storage`:

| Check | Result |
|---|---|
| `srv/labshare` | MATCH (`diff -r`), ownership `1000:2001` preserved |
| `etc/exports.d/labshare.exports` | MATCH (`cmp`) |
| `etc/ufw/user.rules` | MATCH (`cmp`) |
| `etc/fstab` | MATCH (`cmp`) |
| Sidecar `sha256sum -c` | OK |

### 6.4 Negative test: stack down

```
docker compose stop app
systemctl start lab-backup.service
  -> exit 3, "Nextcloud app container is not running", service marked failed
  -> no archive written, maintenance mode remained off
docker compose start app -> status.php: installed=true, maintenance=false
```

### 6.5 Retention test

With `DEST=/var/tmp/retention-test KEEP=2` and three seeded old archives, two consecutive runs left
exactly the two newest. The host pull was separately tested to keep the three newest per VM.

## 7. Problems found (and why the restore test mattered)

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | Restored `config/config.php` contained `'maintenance' => true` | the volume read happens **inside** maintenance mode, and `occ maintenance:mode --on` persists that flag in `config.php` | after disabling maintenance, re-read only `config/config.php` into the staging tree. Without the restore diff this would have produced a Nextcloud that boots into maintenance mode (ISSUES #25) |
| 2 | `NEXTCLOUD_REQUIRED=0` still ran the Nextcloud branch | condition was `[ "$X" = 1 ] \|\| [ -f compose.yaml ]` | condition is now strictly `= 1`; skip mode is honest (ISSUES #26) |
| 3 | Skip-mode run failed at `tar` | `tar` was always given the `nextcloud` staging path, which does not exist when skipped | tar arguments are built conditionally |

The first one is the lesson of B3: the archive passed `gzip -t`, had the right table count, and
restored 165 matching files — and was still subtly wrong for a real recovery.

## 8. Recovery runbook (used by B14)

Run these from the repo root on the host. `sudo -n` over a plain `ssh` session fails in this lab,
so privileged remote commands go through `scripts/lab.sh sudo`.

```bash
# 1. Pick the newest archive on the VM, or copy one back from the host
./scripts/lab.sh sudo nc 'ls -1t /var/backups/lab/lab-*.tar.gz | head -1'

# 2. Verify the archive before trusting it
./scripts/lab.sh sudo nc 'cd /var/backups/lab && sha256sum -c <archive>.sha256'

# 3. Extract into a scratch root (never over / first)
./scripts/lab.sh sudo nc 'rm -rf /var/tmp/restore-test && mkdir -p /var/tmp/restore-test'
./scripts/lab.sh sudo nc 'tar -xzf /var/backups/lab/<archive> -C /var/tmp/restore-test'

# 4a. System config: copy back only what is needed, or diff first
./scripts/lab.sh sudo nc 'diff -r /var/tmp/restore-test/var/www/labsite /var/www/labsite'

# 4b. Nextcloud DB: load into a scratch schema, then swap if correct
./scripts/lab.sh sudo nc 'cd /home/labadmin/nextcloud && docker compose exec -T db sh -c \
  "exec mariadb -u root -p\"\$MARIADB_ROOT_PASSWORD\" -e \"CREATE DATABASE nextcloud_restore\""'
./scripts/lab.sh sudo nc 'zcat /var/tmp/restore-test/nextcloud/db.sql.gz | \
  (cd /home/labadmin/nextcloud && docker compose exec -T db sh -c \
   "exec mariadb -u root -p\"\$MARIADB_ROOT_PASSWORD\" nextcloud_restore")'

# 4c. Nextcloud files: restore into the volume (stack stopped)
./scripts/lab.sh sudo nc 'cd /home/labadmin/nextcloud && docker compose stop app'
./scripts/lab.sh sudo nc 'docker run --rm -v nextcloud_nc_data:/data \
  -v /var/tmp/restore-test/nextcloud/volume:/src:ro nextcloud:apache \
  sh -c "cp -a /src/. /data/"'
./scripts/lab.sh sudo nc 'cd /home/labadmin/nextcloud && docker compose start app'

# 5. Prove it
curl -s http://192.168.56.11:8082/status.php     # installed true, maintenance false
./scripts/lab.sh ssh nc 'cd /home/labadmin/nextcloud && docker compose exec -T -u www-data app php occ status'
```

Automated equivalent for the comparison step:

```bash
./scripts/lab.sh sudo nc '/usr/local/sbin/03-restore-test.sh /var/backups/lab/<archive>'
```

Recovery time measured: data restore <15 s; a full VM rebuild is B14's exercise.

## 9. Note for B11 (firewall lockout)

Recorded now because it has bitten the owner before: a firewall/brute-force tuning pass can lock
the administrator out — with Fail2Ban jails (repeated logins, a bad password, an aggressive
`nginx-http-auth`/`nginx-limit-req` jail) or with a UFW rule change applied from the only session.
The brief was later updated (**2026-12-01**) to ask for **UFW + ClamAV instead of Fail2Ban**, so
B11 must:

- keep explicit UFW allow rules for `127.0.0.1/8`, `::1` and `192.168.56.0/24` (admin host and
  labnet), and never remove the SSH rule before adding its replacement,
- apply changes from a second SSH session, not the only one,
- keep an out-of-band recovery path (VirtualBox console, or SSH from the other VM) before enabling,
- verify the admin path still works (`ssh nc 'hostname'` from the host) after every rule change.

If a Fail2Ban jail is added later, also set `ignoreip = 127.0.0.1/8 ::1 192.168.56.0/24`, tune
`maxretry`/`findtime` per jail, and check `fail2ban-client status <jail>` for the admin IP.

## 10. Rollback

- Backups are additive; to stop the schedule: `sudo systemctl disable --now lab-backup.timer` on
  either VM.
- To stop the host pull: remove the 03:15 crontab line.
- Restores were tested in `/var/tmp`; delete those directories freely.
- VM state: restore snapshots `B03-pre` (before) or `B03-done` (after).
- Old B1 manual artifacts (`nextcloud-data/db-20261127-055316`) can be removed once the integrated
  archives have a few days of history — ask before deleting.

## 11. What I learned

The schedule and the checksum were the easy half. The restore is where the design was actually
tested: the archive was internally valid, restored the right number of tables and 165 matching
files, and still carried a `config.php` that said `maintenance => true`. Nothing short of
extracting it and diffing exposed that. Two other lessons: "off-box" has to be exercised from the
other box (the cross-VM manifest is the proof, not the copy command), and a backup script needs a
failure mode that is loud — exiting 3 with no archive beats writing a Nextcloud-less archive that
looks successful. Finally, separating reproducible application code from irreplaceable data kept a
week of backups at 121 MB instead of ~1 GB, which is what makes nightly retention practical.
