# Maintenance pass — B3 warnings

**Date:** 2026-11-27 · **Scope:** the warnings recorded at the end of B3
**Snapshots:** `B03-fix-pre`, `B03-fix-done` on both VMs

---

## 1. Why this pass

B3 finished with three practical warnings and one planning note. All three practical items are
closed here; the firewall-lockout item stays open by design because it is B11's subject.

## 2. Fixed

| # | Warning | Fix | Verification |
|---|---|---|---|
| 1 | `/srv/labshare` was tarred **live**, so a client write could tear a file inside the archive | backup now `rsync`es the share into a staging dir and repeats until a pass reports **0 changes** (max 3), then tars the static staging tree. If the share never stabilises the run fails loudly. Also added `flock` so two runs cannot overlap | `rsync pass 1: 3 change(s)`, `pass 2: 0 change(s)`, `staged 1 file`; archive restored and `diff -r` matched the live share; share still readable from VM1 during/after |
| 2 | Host pull at 03:15 did nothing if the host was off | pull script reads the **remote checksum first** and skips the 121 MB download when the host already has that exact archive; host cron changed to **hourly** (`15 * * * *`), so a missed window is caught within an hour | first run pulled and pruned (9.6 s); second run said `[nc] up to date`, `[storage] up to date` (3.6 s, no download); host keeps 3 per VM |
| 3 | Scratch DB `nextcloud_restore` and `/var/tmp/restore-*` trees were left behind | `03-restore-test.sh` accepts `CLEANUP=1` and drops the scratch DB + dirs on success (kept on failure for diagnosis); ran it with cleanup and removed the earlier cross-VM leftovers | `scratch dirs gone`, `scratch DB dropped`; VM2 `/var/tmp/restore-*` and `/tmp/restore-crossvm.tar.gz` removed |

Also tidied the host layout: the stale A10-era flat archive was **moved** (not deleted) into
`backups/nc/`, so every host copy now lives under `backups/<vm>/`.

## 3. Why rsync staging instead of quiescing NFS

The first attempt was `exportfs -u /srv/labshare`, but this exportfs build rejects that syntax
(`Invalid export syntax`), and stopping `nfs-server` would leave the client with a hard-mounted
filesystem timing out. There is no LVM on `storage-server` (`/dev/sda2` is plain ext4), so there is
no cheap block-level snapshot either.

rsync staging gives the property that matters: the archive is built from a tree nothing is writing
to, and the repeat-until-stable loop proves the copy was not changing. The client keeps working
throughout, and an unstable share produces a failed backup rather than a silently torn one.

## 4. Not changed (by design)

| Item | Why |
|---|---|
| Firewall lockout protection | This is B11's implementation under the **updated brief (UFW + ClamAV instead of Fail2Ban)**. The constraint is recorded as `ISSUES.md` #27: keep loopback + `192.168.56.0/24` allow rules, change rules from a second session, keep a console/other-VM recovery path, and verify the admin path after each change (jail `ignoreip` only if Fail2Ban is added later) |
| B1 manual `nextcloud-*` artifacts on VM1 | They are backups; removing them needs explicit confirmation. The integrated archive supersedes them |
| `nextcloud.log` excluded from restore diffs | Runtime log, appended by every request; not user data |
| `docker` group ≈ root, NAT SSH blocked, host-only NFS | Accepted design decisions from the A1–B2 pass |

## 5. End-state verification

```
VM1 timer: active, next 2026-11-28 02:32
VM2 timer: active, next 2026-11-28 02:32
host cron: 15 * * * *  ./scripts/10-pull-backup.sh   (hourly, checksum skip)
site 200   /app/ 200
Nextcloud: installed=true maintenance=false
/mnt/labshare mounted; share readable; ssh storage -> storage-server
failed units: 0 on both VMs
host copies: backups/nc (3), backups/storage (3)
```

Snapshots `B03-fix-pre` and `B03-fix-done` exist on both VMs, so the pass is reversible.

## 6. What I learned

The tempting fix — unexport the share for the duration of the tar — was both unsupported by this
exportfs build and hostile to the client. The better fix changed *where* the archive is built from
instead of trying to freeze the world: copy, prove the copy is stable, then archive the copy. The
same pattern applied to the pull: the real question was not "schedule it later" but "make a repeat
cheap", which let the schedule run hourly and absorb a host that was off. And a restore script that
leaves scratch databases behind is a small mess that compounds; cleaning up on success, while
keeping it on failure, is the right default.
