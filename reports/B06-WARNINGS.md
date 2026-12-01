# B06 — potential issues and fixes

**Date:** 2026-12-01 · **Scope:** issues found while building, testing and hardening B06
**Snapshots:** `B06-pre`, `B06-done`, `B06-fix-done` (both VMs)

---

## 1. Why this pass

B06 passed its original 8-case threshold test, but the test only exercised a **healthy** scratch
filesystem. Reviewing the script against the real failure mode it exists to catch — a filesystem that
stops answering — exposed one serious design flaw and three smaller ones. The serious one is worth
stating plainly: a monitoring script that loses all visibility when a single mount is unhealthy is
not monitoring. This pass makes collection failure-isolating, makes warnings explain themselves,
and adds tests for the failure paths rather than only the happy path.

## 2. Fixed

| # | Issue | Why it mattered | Fix | Verification |
|---|---|---|---|---|
| 1 | Collection used one bulk `df -PT -B1`; a single stale NFS mount made the command time out and the script exit 3 with **no filesystem data at all** | The report is most needed exactly when a mount is unhealthy. A hung NFS handle on `/mnt/labshare` would have hidden `/` too, so the operator could not tell "storage server is down" from "root is full" | Enumerate mounts with `findmnt -rno TARGET,FSTYPE,SOURCE` (reads `/proc/self/mountinfo`, never `statfs`, so enumeration cannot block) and run a separate `timeout 10 df` per mount. Unreadable mounts are listed under **`COULD NOT READ`**, the local disks still report, and the run exits **3** | New test case installs a `df` shim that fails only for the loopback mount: `/` still appears, the scratch mount appears under `errors[].mount` and **not** as a filesystem, exit is 3. Live runs on NC and Storage unchanged at exit 0 |
| 2 | The inode query `df -i --output=itotal,iused,iavail,ipcent` fails: GNU coreutils refuses `-i` together with `--output` (`cannot use --output and -i together`) | Inode data silently disappeared from the per-mount rewrite; a script that reports inodes must actually collect them | Request the inode columns from `--output` alone; no `-i` flag | `df -B1 --output=itotal,iused,iavail,ipcent -- /` returns `2621440 213878 2407562 9%`; NC shows `/` 9 %, `/mnt/labshare` 8 % |
| 3 | The free-space floors were validated for value but not for order: `--min-free-warn 1 --min-free-crit 5` was accepted | With warn < crit, *more* free space is "critical" than "warning" — the alert can never fire sensibly, and the operator gets a silent contradiction | Refuse the run with exit 3 when the warning floor is below the critical floor | Test asserts `--min-free-warn 1 --min-free-crit 5` → exit 3; the report prints the floors it actually applied |
| 4 | A `WARN`/`CRIT` row showed a status but not the signal that fired | Used % and the absolute floor can disagree; without the reason the operator must re-derive the threshold from size/avail by hand, and the JSON had nothing to alert on | Compute a reason list per filesystem (`used 82%`, `free 743.3 MiB`, `inodes 91%`, or `ok`), add a **`REASON`** text column and a `reasons` array in JSON | Text report shows `WARN … 82% used 82%`; JSON `reasons:["used 82%"]`; all-OK rows show `ok` |

## 3. Accepted by design

| # | Item | Why |
|---|---|---|
| 5 | No timer or cron job is installed | The B06 brief asks for the script, not a schedule. `--quiet` and exit 0/1/2/3 exist so a later task can wire it into cron/systemd without changing the script; the report shows the one-line cron example |
| 6 | Inode numbers on the NFS mount are whatever the server reports | The client cannot measure server inodes independently; `df` on the client is the supported view and matches what the storage node reports. Local inodes are exact |
| 7 | Mountpoints containing whitespace would appear escaped by `findmnt -r` (`\x20`) and then be handed to `df` escaped | The lab has no such mountpoints, and the alternative (parsing `mountinfo` by hand) adds more risk than it removes. Recorded so a future exotic mount is diagnosed in seconds |
| 8 | If the inode query fails, capacity data is still reported and the run is **not** marked incomplete | Inodes are informational here; a filesystem without an inode table (vfat) legitimately reports nothing. Losing capacity data because an optional column failed would repeat issue 1 in miniature |
| 9 | `--du` on a root-only path exits 3 instead of printing a partial size | `du` cannot read what it may not traverse; a partial total would be a wrong number presented confidently. The capacity table still prints, and the `COULD NOT READ` section names the path |

## 4. End-state verification

```
report:       findmnt enumeration + per-mount timeout 10 df; no bulk df
text:         STATUS MOUNT TYPE SIZE USED AVAIL USE% REASON
json:         filesystems[].reasons, errors[], summary.{ok,warning,critical,errors,status,exit_code}
thresholds:   used 80/90, free 5/1 GiB (floor >= 4x warn), inodes 85/95; ordering validated
exit codes:   0 OK, 1 warning, 2 critical, 3 incomplete collection
tests:        10/10 against /usr/local/sbin/lab-storage-report
live NC:      / 33% ok, /mnt/labshare 22% ok, inodes 9%/8%, exit 0
live Storage: / 22% ok, exit 0
read-only:    no rm/unlink/shred/truncate/find -delete in the installed copy
cleanup:      no loop device, mount or /var/tmp/b06-test.* left behind
snapshots:    NC and Storage B06-pre -> B06-done -> B06-fix-done
```

Evidence is committed under `docs/evidence/B06/` and embedded in the main report: the live report
on NC and Storage, the JSON document, the 10/10 threshold test, and a forced warning showing the
new `REASON` column. Each image is rendered from a captured run by `scripts/render-evidence.py`
(see `docs/evidence/README.md`), not hand-edited.

## 5. What I learned

The first version of B06 was correct on a healthy system and useless on a sick one — exactly
backwards. The fix was not more parsing but a different shape: enumerate cheaply from the kernel's
mount table, then make each measurement independent and bounded. The `df` shim test is the part I
would keep forever, because failure isolation is invisible until you deliberately break one mount.
The other lesson is about warning quality: an alert that says `WARN` and stops is a puzzle, while
`WARN … used 82%` is an instruction. And a threshold pair whose order is not validated is not a
threshold, it is a coin flip.
