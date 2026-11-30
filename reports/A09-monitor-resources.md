# A09 — Monitor system resources

**Phase:** A (Fundamentals) · **Difficulty:** Medium · **Date:** 2026-11-26
**Target:** `nc-server` (2 vCPU · 3.8 GiB RAM · 40 GB disk) · **Status:** ✅ Done and verified
**Snapshots:** `A09-pre`, `A09-done`
**Raw capture:** `artifacts/A09-monitor.txt` (179 lines), script: `scripts/09-monitor.sh`

---

## 1. Objective

Measure what the VM actually does under load instead of guessing: baseline it, drive CPU, memory
and disk with `stress-ng` while sampling with `vmstat`, `mpstat`, `iostat` and `free`, then confirm
everything returns to baseline and the hosted site stays available.

## 2. Tools

| Tool | Purpose | Status |
|---|---|---|
| `htop` | interactive process/CPU/memory view | already installed |
| `sysstat` (`vmstat`, `mpstat`, `iostat`, `pidstat`, `sar`) | batch sampling + history | already installed, collection was **off** |
| `stress-ng` 0.17.06 | controlled CPU / VM / disk load | installed (`apt`, ~2 MB) |
| `iotop` | per-process I/O (needs root) | installed |

`/etc/default/sysstat` had `ENABLED="false"`, so `sar` had no history. Changed to `true` and
restarted the service; the `sysstat-collect.timer` now writes every 10 minutes
(`/var/log/sysstat/sa26` created). That matters for later work — after an incident, `sar -u -f`
answers "what was the load at 03:00?" when nothing was watching live.

## 3. Baseline (idle, 06:12:42 UTC)

```
load average: 0.37, 0.16, 0.05
Mem:  3915 total · 475 used · 2804 free · 862 buff/cache · 3440 available
Swap: 0 (none configured)
df /: 3.7G used of 40G (10%)
```

```
vmstat 1 5 → r 0-1, b 0, si 0, so 0, us 0, sy 1, id 99, wa 0
mpstat     → all 96.75 % idle
iostat sda → 2 r/s, 1 w/s, %util 0.13
```

## 4. CPU load — `stress-ng --cpu 2 --timeout 45s`

```
stress-ng: metrc: cpu  191157  45.00  84.93  0.35  4247.84  2241.70
stress-ng: info:  passed: 2: cpu (2) · failed: 0
```

`mpstat -P ALL 1 45` average while running:

| CPU | %usr | %sys | %iowait | %idle |
|---|---|---|---|---|
| all | **94.37** | 0.86 | 0.03 | **3.35** |
| 0 | 93.82 | 0.80 | 0.07 | 3.35 |
| 1 | 94.92 | 0.93 | 0.00 | 3.36 |

`vmstat` 1-minute load average climbed to **2.00** — exactly the number of vCPUs, which is the
textbook meaning of a fully saturated CPU on Linux: load ≈ runnable tasks, so 2.00 on 2 cores means
"every core has exactly one thing to do".

**Why 94 % and not 100 %:** `%usr` counts only user-space time; the remaining ~3 % idle is sampling
artefact plus the fact that `stress-ng` itself needs a little time to fork/exit between bogo
operations. A 1-minute load of 2.00 with 94 % user time is a saturated machine, not a half-idle one.

## 5. Memory load — `stress-ng --vm 1 --vm-bytes 1G --timeout 30s`

```
stress-ng: metrc: vm  2783338  30.03  23.90  6.12  92674.43  92721.51
```

`free -m` samples during the run:

| Time | used | available |
|---|---|---|
| 06:13:35 (before) | 488 MiB | 3427 MiB |
| 06:13:39 | **1502 MiB** | 2413 MiB |
| 06:13:56 | **1632 MiB** | 2283 MiB |
| 06:14:06 | 1521 MiB | 2394 MiB |

`vmstat` shows `free` dropping from ~2.85 GB to ~1.68 GB and **`si`/`so` staying 0** — no swapping.
That is not resilience, it is a property of this VM: **there is no swap at all** (`Swap: 0`), so a
workload larger than RAM would be killed by the OOM killer instead of slowing down. Recorded as
`ISSUES.md` #16.

The sawtooth in the samples (1502 → 1632 → 721 → 1521) is normal: `stress-ng --vm` allocates,
touches and frees its buffer repeatedly rather than holding a fixed block.

## 5a. Fix applied: swap added (2026-11-27)

The finding above was fixed rather than left as a note.

```bash
dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none   # 2 GiB on a 34 GiB-free disk
chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo "/swapfile none swap sw 0 0" >> /etc/fstab
echo "vm.swappiness=10" > /etc/sysctl.d/99-lab-swap.conf && sysctl -p /etc/sysctl.d/99-lab-swap.conf
```

Verification:

```
swapon --show → /swapfile file 2G 0B -2
free -h       → Swap: 2.0Gi total, 0B used, 2.0Gi free
swappiness    → 10
fstab         → /swapfile none swap sw 0 0
swapoff /swapfile && swapon -a → /swapfile active again   (proves the fstab entry, not just the session)
findmnt --verify → 0 errors, 1 warning (expected: "non-bind mount source /swapfile is a regular file")
```

**Deliberate omission:** no 3.5 GiB allocation was run to force `si/so > 0`. The host had only
3.2 GiB available at the time, so driving the VM to its 3.8 GiB limit would have made the *host*
swap and risked the user's running applications. Activation, accounting and persistence are proven;
actual page-out behaviour is standard kernel behaviour from here.

Snapshot after the fix: `A09-swap-done` (plus `A09-swap-pre` before it).

## 6. Disk load — `stress-ng --hdd 2 --hdd-bytes 256M --timeout 30s`

```
stress-ng: metrc: hdd  67584  31.23  0.83  4.07  2164.19  13791.65
```

`iostat -xz 1` samples for `sda` during the run:

| w/s | wkB/s | w_await (ms) | aqu-sz | %util |
|---|---|---|---|---|
| 107.9 | 124 713 | 62.2 | 6.71 | **97.8** |
| 178.0 | 193 024 | 41.0 | 7.30 | **97.7** |
| 201.0 | 218 994 | 31.5 | 6.34 | **95.6** |
| 109.0 | 126 464 | 67.4 | 7.35 | **98.9** |

**How to read this:** `%util` near 100 means the device was busy almost every millisecond — the disk
was the bottleneck, not the CPU (the `stress-ng` process used under 5 s of CPU over 31 s). `w_await`
31–67 ms is the average time a write waited; on a quiet disk the same test waits <5 ms. `aqu-sz ~7`
means about seven writes were queued on average. Throughput of 120–220 MB/s is respectable for a
VirtualBox virtual disk on this host. Reads stayed at 0 because the test only writes.

## 7. Availability under load

With both vCPUs pinned by `stress-ng`, the site was still served:

| Path | Code | Latency (5 samples) |
|---|---|---|
| static `/` | 200 ×5 | 0.0003 – 0.016 s |
| proxied `/app/` | 200 ×5 | 0.003 – 0.016 s |

The proxy path is consistently a few milliseconds slower — that is the extra hop
(nginx → loopback → container), exactly as designed.

## 8. Recovery

```
06:14:39  load average: 1.46, 0.62, 0.23      ← 1-min still decaying, 15-min already back
Mem: 466 used · 2809 free · 3449 available    ← identical to baseline
top: no stress-ng processes; top CPU user is a kworker at 0.2 %
```

`load average` has three windows by design: the 1-minute value lags the end of the test, the 5- and
15-minute values prove the system was idle before it. Memory returned to baseline because
`stress-ng` frees what it allocates. Disk usage unchanged (`3.7G`, 10 %); no leftover files in
`/var/tmp`, and `pgrep stress-ng` → none.

## 9. Reading the instruments (cheat sheet)

| Column | Means | Healthy | Here under load |
|---|---|---|---|
| `r` | runnable tasks | ≤ vCPU count | 2 |
| `b` | blocked on I/O | 0 | 0 for CPU/RAM, rises for disk |
| `si`/`so` | swap in/out (KB/s) | 0 | 0 (no swap) |
| `wa` | % CPU waiting on I/O | low | 0 for CPU/RAM |
| `%util` | device busy time | < 60 % | 96–99 % |
| `w_await` | avg write wait (ms) | < 10 | 31–67 |
| `aqu-sz` | queued requests | < 1 | 6–7 |
| `loadavg` | runnable + uninterruptible | ≤ vCPU | 2.00 / 2 vCPU |

## 10. Problems hit and fixes

| # | Observation | Cause / fix |
|---|---|---|
| 1 | `sar` had no past data | `ENABLED="false"` in `/etc/default/sysstat`; set to `true`, restarted, timer now active |
| 2 | `stress-ng` warns about `sched_autogroup_enabled is 1` | informational: autogroup can distort scheduling metrics for non-TTY processes; irrelevant here since both stressors ran in the same session |
| 3 | Memory stress never triggers swap | VM has no swap; the correct conclusion is "OOM risk", not "great memory management" (`ISSUES.md` #16) |
| 4 | `htop`/`iotop` output cannot be captured non-interactively | used their batch equivalents (`ps --sort=-%cpu`, `iostat`, `pidstat`); htop remains for live use |

## 11. Rollback

Only additive changes: two packages, `ENABLED="true"` in `/etc/default/sysstat`, and the script in
`scripts/`. Undo with `apt-get remove stress-ng iotop`, `sed -i 's/ENABLED="true"/ENABLED="false"/'
/etc/default/sysstat`, or restore snapshot `A09-pre` (which also reverts the sysstat change).

## 12. What I learned

The numbers only become useful when they are read as a *shape*. CPU saturation is not "100 % in
top" — it is `loadavg` equal to the core count (2.00 on 2 vCPU) with `%usr` high and `%idle` near
zero, which is what the samples show. Disk saturation is not "high MB/s" either: 124 MB/s at
`%util 97.8` and `w_await 62 ms` means queues, while the same throughput at low `%util` would be
healthy. The memory test taught the most important operational fact of the day: `si`/`so = 0` did
not prove the VM handles pressure well — it proved there is no swap to fall back on, so the failure
mode above 3.8 GiB is the OOM killer, not slowness. And the availability check under full load
(200s at 0.3–16 ms) is the kind of evidence a monitoring task should end with: pressure on the
machine is not the same thing as pressure on the service.
