# A10 — Automate backups

**Phase:** A (Fundamentals) · **Difficulty:** Medium · **Date:** 2026-11-27
**Target:** `nc-server` + host copy · **Status:** ✅ Done and verified
**Snapshots:** `A10-pre`, `A10-done`, `PHASE-A-COMPLETE` (both VMs)

---

## 1. Objective

Make backups automatic, checked and restorable — not a `tar` command remembered once. Deliver a
nightly systemd-timer backup of everything that is not reproducible from the repo, prove the archive
restores byte-for-byte, keep a rolling window, and keep a copy outside the VM.

## 2. What is backed up and why

| Path in archive | Why it cannot be rebuilt |
|---|---|
| `var/www/labsite/` | the A02 site content (root-owned, edited in place) |
| `etc/nginx/nginx.conf`, `etc/nginx/sites-available/` | A02/A08 site + proxy config, hand-edited |
| `etc/ssh/sshd_config.d/` | A05 hardening drop-in and cloud-init's file |
| `etc/ufw/user.rules` | A07/A08 firewall rules as UFW stored them |
| `home/labadmin/docker-labsite/` | A06/A08 Dockerfile + page source (image is rebuildable from it) |

Deliberately **not** backed up: the Docker image (rebuildable), OS packages (snapshot/ISO), logs,
and the swapfile. Backing up the image would turn an 8 KB archive into ~100 MB of redundant bytes.

## 3. Design

| Decision | Reason |
|---|---|
| Paths stored **relative to `/`** (`tar -C /`) | restore needs no `-P` and cannot escape a scratch root: `tar -xzf a.tgz -C /tmp/restore-root` |
| Archive `chmod 600`, dir `700`, root-owned | contains sshd/UFW config; a future version may contain secrets |
| `sha256` sidecar per archive | detects corruption in transit and on disk |
| `tar -tzf` before publishing the file | a truncated archive is caught at creation, not at restore time |
| Fail if a source is missing | a silently thin backup is worse than a failed one |
| `KEEP=7` rotation, newest first | bounded disk use, one week of history |
| systemd timer `02:30`, `Persistent=true` | survives VM downtime; missed run happens at next boot |
| `RandomizedDelaySec=300` | avoids every lab VM hitting disks at the same second |
| Collision-safe filename (`-1`, `-2` suffix) | two runs in one second must not overwrite each other |

## 4. Implementation

| Repo file | Installed as |
|---|---|
| `configs/lab-backup.sh` | `/usr/local/sbin/lab-backup.sh` (755, root) |
| `configs/lab-backup.service` | `/etc/systemd/system/lab-backup.service` |
| `configs/lab-backup.timer` | `/etc/systemd/system/lab-backup.timer` |
| `scripts/10-pull-backup.sh` | host-side pull (not installed on the VM) |

```bash
install -m 755 -o root -g root /tmp/lab-backup.sh /usr/local/sbin/lab-backup.sh
install -m 644 ... /etc/systemd/system/lab-backup.{service,timer}
systemctl daemon-reload
systemctl enable --now lab-backup.timer
systemctl start lab-backup.service
```

Manual run output:

```
2026-11-27T05:38:10+00:00 OK /var/backups/lab/lab-20261127-053810.tar.gz size=8.0K files=13
2026-11-27T05:38:10+00:00 done
Result=success  ExecMainStatus=0
```

Timer scheduled: `Sat 2026-11-28 02:33:09 UTC`, unit enabled and active.

## 5. Verification

### 5.1 Integrity

```
$ sha256sum -c ./*.sha256
lab-20261127-053830.tar.gz: OK
lab-20261127-053831.tar.gz: OK
lab-20261127-053846-1.tar.gz: OK
lab-20261127-053846.tar.gz: OK
```

Archive contents (13 entries) are exactly the five source paths.

### 5.2 Restore test (the only real proof)

```bash
A=$(ls -1t /var/backups/lab/lab-*.tar.gz | head -1)
mkdir -p /tmp/restore-test && tar -xzf "$A" -C /tmp/restore-test
diff -r /tmp/restore-test/var/www/labsite /var/www/labsite
cmp  /tmp/restore-test/etc/nginx/sites-available/labsite /etc/nginx/sites-available/labsite
diff -r /tmp/restore-test/etc/ssh/sshd_config.d /etc/ssh/sshd_config.d
cmp  /tmp/restore-test/etc/ufw/user.rules /etc/ufw/user.rules
diff -r /tmp/restore-test/home/labadmin/docker-labsite /home/labadmin/docker-labsite
```

Result:

```
site: identical
nginx site config: identical
sshd drop-ins: identical
ufw rules: identical
docker context: identical
```

### 5.3 Rotation

`KEEP=2` was used to make rotation observable within a test window:

```
run 2 → OK lab-20261127-053831.tar.gz
        prune /var/backups/lab/lab-20261127-053810.tar.gz
```

The pruned archive's `.sha256` sidecar was removed with it, leaving no orphan checksums.

### 5.4 Off-box copy

`scripts/10-pull-backup.sh nc` pulls the newest archive over the labnet SSH path and verifies the
SHA-256 **on both sides** before reporting success:

```
ok: lab-20261127-053846-1.tar.gz (8.0K, 13 entries) sha256=9bb49754f357fb5c623e3ad99c20dc180fb6334a03a06f47b92b657598e3e525
```

Host copy in `backups/` (gitignored) passes `sha256sum -c` independently, and lists correctly with
`tar -tzf` — i.e. the copy is not just the same size, it is a valid archive.

### 5.5 Service availability

`/` → 200, `/app/` → 200 after all backup runs (the backup is read-only with respect to the site).

## 6. Restore runbook

```bash
# 1. list what exists
ls -lt /var/backups/lab/

# 2. verify before trusting
cd /var/backups/lab && sha256sum -c lab-YYYYmmdd-HHMMSS.tar.gz.sha256

# 3. extract into a scratch root first
mkdir -p /tmp/restore && tar -xzf lab-YYYYmmdd-HHMMSS.tar.gz -C /tmp/restore

# 4. compare, then copy only what is needed
diff -r /tmp/restore/var/www/labsite /var/www/labsite
rsync -a /tmp/restore/var/www/labsite/ /var/www/labsite/

# 5. reload the services whose config was restored
nginx -t && systemctl reload nginx
sshd -t && systemctl reload ssh
ufw reload
```

Step 3 matters: extracting straight over `/` would overwrite live config with no chance to compare,
and a bad archive would turn a small incident into an outage.

## 7. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | A second run inside the same second **overwrote** the first archive | filename was `lab-<second>.tar.gz` | collision-safe suffix (`-1`, `-2`); proved by two runs producing distinct files (`ISSUES.md` #17) |
| 2 | `ls -1t` order looked "wrong" after the collision test | the overwrite replaced an archive but kept the old mtime ordering impression | after the fix, all four archives are distinct and each checksum verifies |
| 3 | Pull could not read `/var/backups/lab` as `labadmin` | directory is `700 root`, by design | pull goes through `lab.sh sudo` and streams `cat` to the host; checksum compares both ends |

## 8. What I learned

The valuable part of a backup is the restore, not the archive. `diff -r` against a scratch extraction
turned "the script exited 0" into "these five paths are byte-identical to the live system", and the
same scratch-root habit (`tar -C /tmp/restore`) is what keeps a restore from being a second outage.
Checksums earned their place twice: once as the gate before an archive is published, and once to
prove the copy that crossed the VM boundary is the same bytes. The rotation test also caught a real
bug that would never appear in a daily schedule — same-second runs overwriting each other — which is
exactly why testing with `KEEP=2` and two quick runs is worth the two minutes. Finally, "automated"
means a timer with `Persistent=true` and a unit that shows up in `systemctl --failed`, not a cron line
someone has to remember to check.
