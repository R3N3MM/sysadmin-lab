# B06 — Storage capacity monitoring script

**Phase:** B (Server services) · **Difficulty:** Easy · **Date:** 2026-12-01
**Target:** both VMs; primary run on `nc-server` (includes the NFS mount)
**Status:** ✅ Done and verified
**Snapshots:** `B06-pre`, `B06-done`, `B06-fix-done` (both VMs)
**Artifact:** `scripts/06-storage-report.sh` (installed as `/usr/local/sbin/lab-storage-report`)
**Test:** `scripts/06-threshold-test.sh` (10 assertions, all passing)

---

## 1. Objective

Report filesystem capacity, used space, available space and percentage used, test the report
against a **known threshold**, explain how that threshold is calculated, and never delete data as
part of monitoring.

## 2. What the script reports

Per real filesystem (local disk and NFS/CIFS; tmpfs/overlay/proc and friends are filtered out):

| Field | Source | Example |
|---|---|---|
| Status | computed severity (OK / WARN / CRIT) | `WARN` |
| Mountpoint | `findmnt` (target) | `/`, `/mnt/labshare` |
| Type | `findmnt` (fstype) | `ext4`, `nfs4` |
| Size | `df -B1 --output=size` (exact bytes, humanised) | `39.1 GiB` |
| Used | `df -B1 --output=used` | `12.1 GiB` |
| Available | `df -B1 --output=avail` (non-root available, excludes ext4's reserved blocks) | `25.0 GiB` |
| Use % | `df --output=pcent`, recomputed from used/available if missing | `33%` |
| Reason | the signal(s) that set the severity, e.g. `used 82%`, `free 743.3 MiB`, `inodes 91%`, or `ok` | `used 82%` |

A second table shows **inode** total/used/free/percentage, and `--du PATH` adds a read-only
`du -x -sh` for a chosen path. `--json` emits the same data with byte counts (including a
`reasons` array and an `errors` array) for future monitoring, and `--quiet` prints only non-OK
filesystems plus the summary (cron mode).

**Collection is per mount.** The script enumerates mounts with `findmnt -rno TARGET,FSTYPE,SOURCE`
(which reads `/proc/self/mountinfo` and never touches the filesystem) and then runs a separate,
`timeout`-bounded `df` for each real filesystem. If one mount cannot be read — a stale NFS handle
is the realistic case — it goes under a **`COULD NOT READ`** heading with the error, every other
filesystem still reports normally, and the run exits **3** to say "data incomplete" without
pretending the local disks are unhealthy. This replaced a single bulk `df`, where one hung mount
made the whole report time out and hid everything.

The script also monitors the NFS share mounted from Storage Server: the client sees the *server's*
filesystem capacity, so the dashboard is not blind to the storage node.

## 3. Thresholds and how they are calculated

Two independent signals per filesystem, plus inodes. **The worst signal wins**, and every report
prints the active thresholds so an alarm is auditable.

| Signal | Warning | Critical | Default source |
|---|---|---|---|
| Used percentage | ≥ 80 % | ≥ 90 % | `--warn`, `--crit` / `WARN_PCT`, `CRIT_PCT` |
| Absolute free space | < 5 GiB | < 1 GiB | `--min-free-warn`, `--min-free-crit` |
| Inode percentage | ≥ 85 % | ≥ 95 % | `--inode-warn`, `--inode-crit` |

**Why 80 / 90 %.** ext4 reserves ~5 % of blocks for root by default, and normal (non-root) writes
begin to fail before the filesystem is 100 % full. Lab growth is bursty: Nextcloud uploads, MariaDB
dumps, a 121 MB daily backup archive, Docker images. At 80 % on the 39 GiB root there is still
~7.8 GiB free, which is several days of normal growth and enough time to expand or clean up; 90 %
is the emergency line where a single large upload or DB dump can start failing.

**Why an absolute floor as well.** A percentage alone can hide a small margin: on a 39 GiB disk,
5 GiB free is ~87 % used — the floor warns *before* the 90 % percentage line. It also stops a
large volume from looking safe at a percentage that still leaves little room in absolute terms.

**Small-volume guard.** The absolute floor only applies to volumes at least **4 × the warning
floor** (20 GiB with the defaults), i.e. where the floor is at most 25 % of capacity. A 1 GiB
`/boot/efi` with 350 MiB free is normal and must not be "critical"; small filesystems are judged by
percentage instead. This guard was added after the first host smoke test flagged a 65 %-used
1 GiB ESP as CRIT.

**Why inodes.** ext4 can run out of inodes with free space still available, and Nextcloud/DB
workloads create many small files. The thresholds mirror the percentage model.

All thresholds are configurable by flag or environment variable; invalid values (e.g. `--warn 500`)
are refused with exit 3 rather than silently coerced. Ordering is validated too: `--warn` must not
exceed `--crit`, inode warning must not exceed inode critical, and the **free-space warning floor
must be ≥ the critical floor** (a warning at 1 GiB and a critical at 5 GiB would flag *more* free
space as critical than as warning, which can never produce a sane alert).

## 4. Test against known thresholds

`scripts/06-threshold-test.sh` creates a disposable **512 MiB ext4 filesystem on a loop device**,
fills it to exact levels, and asserts both the reported status and the exit code. Using a scratch
filesystem means the test can reach 92 % and 40 MiB free without touching real data.

| Case | Known fill | Threshold args | Expected | Result |
|---|---|---|---|---|
| Empty filesystem | ~1 % | defaults | OK / exit 0 | ✅ |
| Warn by percentage | 75 % | `--warn 70 --crit 95` | WARN / exit 1 | ✅ |
| Crit by percentage | 92 % | defaults (80/90) | CRIT / exit 2 | ✅ |
| Warn by free floor | 40 MiB free | `--min-free-warn 0.05 --min-free-crit 0.02` | WARN / exit 1 | ✅ |
| Crit by free floor | 12 MiB free | same | CRIT / exit 2 | ✅ |
| Small-volume exemption | 12 MiB free, 512 MiB fs | floor 0.2 GiB (needs 0.8 GiB volume) | OK / exit 0 | ✅ |
| Percentage accuracy | 98 % | neutral 100/100 | `use_pct` equals `df` | ✅ |
| Invalid threshold | — | `--warn 500` | exit 3 | ✅ |
| Inverted free floor | — | `--min-free-warn 1 --min-free-crit 5` | exit 3 | ✅ |
| Failure isolation | `df` shim fails for the scratch mount | — | root still reported, scratch mount in `errors`, exit 3 | ✅ |

The failure-isolation case is the one that proves the warnings-pass fix: a `df` wrapper on `PATH`
fails **only** for the loopback mount. The report still emits `/` and the scratch mount does not
appear as a filesystem — it appears under `errors[].mount` — and the exit code is 3, so a monitoring
system can tell "the NFS server is unreachable" apart from "the disk is full".

### Evidence

All images are rendered from captured runs (see `docs/evidence/README.md`); the command is shown in
each image.

![NC storage report](../docs/evidence/B06/01-report-nc.png)

![Storage storage report](../docs/evidence/B06/02-report-storage.png)

![Threshold test 10/10](../docs/evidence/B06/04-threshold-test.png)

The `REASON` column is visible on a warning: forcing the inode warn threshold to 5 % shows
`WARN / … 33% inodes 9%`, so the operator can see which signal fired.

![Warning reasons](../docs/evidence/B06/05-reasons.png)

The machine-readable output carries the same information, including `reasons[]` and `errors[]`:

![JSON output](../docs/evidence/B06/03-json.png)

Live checks on the real VMs:

```
nc-server        /             ext4   39.1 GiB  12.1 GiB  25.0 GiB   33%  ok    (exit 0)
nc-server        /mnt/labshare nfs4   19.5 GiB   3.9 GiB  14.6 GiB   22%  ok
nc-server        inodes: / 9%, /mnt/labshare 8%
storage-server   /             ext4   19.5 GiB   3.9 GiB  14.6 GiB   22%  ok, inodes 8%

--inode-warn 5            -> WARN, exit 1   (proves inode severity is wired)
--inode-warn 5 --inode-crit 8 -> CRIT, exit 2
--du /home/labadmin       -> 208K (read-only, -x stays on one filesystem)
--json                    -> valid document; mount/errors/reasons/summary all present
--quiet (all OK)          -> "(all filesystems OK)" + summary
--min-free-warn 1 --min-free-crit 5 -> exit 3 (inverted floor refused)
```

The loop filesystem, its mount and the temp directory were removed after the run; no scratch
mount or `/var/tmp/b06-test.*` directory was left behind, and `losetup -a` showed no leftover loop
device.

## 5. Safety

- **Read-only.** The script contains no `rm`, `unlink`, `shred`, `truncate` or `find -delete`
  (verified with a grep over the installed copy). It never closes, compacts or deletes anything —
  cleanup decisions stay with the operator.
- **Per-mount isolation.** Mounts are enumerated from `/proc/self/mountinfo` (via `findmnt`), so
  enumeration itself cannot block, and each filesystem is read by its own `timeout 10 df`. A stale
  NFS handle is listed under `COULD NOT READ` with the error; the local disks still report and the
  run exits **3** (incomplete), which is distinct from a capacity alarm. The old bulk-`df` design is
  gone: there, one hung NFS mount timed out the whole command and the report exited 3 with *no*
  filesystem data at all.
- Thresholds are validated before collection (value ranges **and** ordering, including free-floor
  warn ≥ crit); a bad alert configuration fails loudly.
- `--du` needs read permission on the path; root-only directories (e.g. `/var/backups/lab`, 700)
  fail with exit 3 rather than reporting a misleading size — and, like a mount failure, this now
  leaves the capacity table intact instead of aborting the run.

## 6. Exit codes and use

| Code | Meaning |
|---|---|
| 0 | all filesystems OK |
| 1 | at least one warning |
| 2 | at least one critical |
| 3 | incomplete collection: bad arguments, or at least one filesystem/`--du` path could not be read |

```bash
lab-storage-report                 # human report
lab-storage-report --quiet         # cron: only problems + summary
lab-storage-report --json | jq     # machine-readable, ready for an alert rule
```

A simple schedule (not installed by this task, which only asks for the script):

```cron
0 7 * * * /usr/local/sbin/lab-storage-report --quiet
```

## 7. Files

| File | Purpose |
|---|---|
| `scripts/06-storage-report.sh` | the report (also `/usr/local/sbin/lab-storage-report` on NC) |
| `scripts/06-threshold-test.sh` | reproducible loopback threshold test |
| `scripts/README.md` | toolkit index entry |

## 8. What I learned

The interesting work in a "simple df script" is in the definitions. A percentage without an
absolute margin protects a small root and misleads on a large disk; an absolute floor without a
size guard flags a healthy EFI partition. Parsing `df` needed care too: tab is an IFS *whitespace*
character, so empty fields (vfat's `-` inode percentage) collapsed and silently dropped rows —
switching to `|` fixed it. And the only convincing threshold test is one with a **known fill
level**, which is why the test builds its own 512 MiB filesystem instead of hoping the real disk
happens to be near a boundary.

The bigger lesson came from the warnings pass: a monitor that fails silently is worse than no
monitor. One bulk `df` looked simpler, but it coupled every filesystem together — a single stale
NFS handle took the local disks down with it. Enumerating from mountinfo and bounding each `df`
separately costs a few lines and buys failure isolation, and an explicit exit 3 means an incomplete
report is never mistaken for "all healthy". Finally, a warning row that says `WARN` without saying
*why* forces the operator to re-derive the threshold by hand; the `REASON` column turned out to be
the cheapest useful feature in the whole script.
