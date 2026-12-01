# Maintenance pass — warnings from A1 to B2

**Date:** 2026-11-27 · **Scope:** every warning recorded in `ISSUES.md` and the task reports from A01 through B02
**Snapshots:** `B02-fix-pre`, `B02-fix-done` on both VMs

---

## 1. Why this pass

The user asked whether the accumulated warnings had fixes. Most had already been fixed inside their
own task; four were still open (one "accepted", three never noticed), and one gap was a genuine
brief requirement (VM-to-VM SSH in A10). This pass closes everything that is safely closable and
documents what is deliberately left as-is.

## 2. Fixed in this pass

| # | Warning | Fix | Verification |
|---|---|---|---|
| 15 | Dead VirtualBox forward `127.0.0.1:8081 -> VM1:8081` (returned 000 since A08) | `VBoxManage controlvm nc-server natpf1 delete app` | forwards now only `8080` (site) and `2201`; `8080` → **200**, `/app/` → **200** |
| 21 | **VM2 had no swap** (`Swap: 0B`) — same OOM failure mode as VM1 had | 1 GiB `/swapfile`, `600`, `mkswap`, `swapon`, fstab entry, `vm.swappiness=10` | `swapon --show` → 1024M; `swapoff /swapfile && swapon -a` restores it (fstab proven) |
| 22 | `traceroute` missing on VM1 (A04 used `tracepath`) | `apt-get install traceroute` | `traceroute -n -m 4 1.1.1.1` → `10.0.2.2`, `192.168.1.1`, `196.41.223.6` |
| 23 | **A10 brief gap:** SSH between the two VMs was never tested | dedicated `lab_vm2_ed25519` key on VM1; public half in VM2 `authorized_keys`; `~/.ssh/config` alias `storage` on VM1 | `ssh storage` from VM1 → `storage-server` / `VM1_TO_VM2_OK`; VM2 UFW already allows 22 from labnet |
| — | Host copy of backups had no retention (would grow forever) | `scripts/10-pull-backup.sh` now keeps the 3 newest copies + checksums | seeded 3 old fakes → pull logged `prune host copy …`, exactly 3 remained |

## 3. Already fixed during their own task (no action needed)

| Task | Warning | Where |
|---|---|---|
| A01 | host RAM pressure, missing labnet, FQDN requirement, false readiness probe, stale host key, VMs `aborted` after host reboot | `ISSUES.md` #1–#5, #9 |
| A02 | host ports 8080/8081 occupied by other containers | #7, #8 |
| A04 | first query raced `resolvectl revert` | #10 |
| A05 | `99-*` sshd drop-in would have lost to cloud-init's `50-*` | #11 |
| A07 | `pkill -f` killed its own shell | #13 |
| A08 | `/app` without slash returned 404 | #14 |
| A09 | VM1 had no swap | #16 |
| A10 | same-second backup filename collision | #17 |
| B01 | `mysqldump` missing in `mariadb:11`; 327 MB over-broad archive | #18, #19 |
| B02 | `/etc/exports.d` missing | #20 |

## 4. Deliberately accepted (not defects)

| Warning | Why no change |
|---|---|
| NAT SSH (`127.0.0.1:2201`) is blocked by UFW (#12) | security design: port 22 is allowed only from the lab subnet, and VirtualBox NAT rewrites the source to `10.0.2.2`. Admin path is labnet. A narrow `10.0.2.0/24` rule is documented if ever needed |
| `docker` group membership ≈ root | true on every Docker host; it is an admin group, documented rather than "fixed" |
| UFW `logging low` shows no `ALLOW` lines | intended; 200 responses prove allowed paths. Raise to `medium` only while debugging |
| Host cannot reach NFS port 2049 | intended: the export and the firewall allow only `192.168.56.11` |
| NFSv3 would need ports 111/20048 | the client mounts `vers=4.2` explicitly; opening rpcbind for a hypothetical fallback would weaken the design |
| Host `available` ~1.7–2.3 GiB with Nextcloud running (#24) | containers measure only ~245 MB; the rest is reclaimable page cache plus the user's desktop apps. Stopping the stack frees it; no tuning is justified |
| Report labels A08/A10 vs brief A8/B8 | documentation, not a fault; mapping note added to the B01 report, and B8 will be executed properly in Phase B |

## 5. Still open, by design of the remaining tasks

| Item | Will be handled by |
|---|---|
| Nextcloud DB + data are backed up manually, not by the nightly timer | **B3** (automated backups + tested restoration) |
| VM2 configuration/data not in the nightly backup | **B3** |
| No firewall lockout protection / no malware scanning | **B11 (UFW + ClamAV)** |
| Unattended security updates not configured | **B13** |
| No independent restore target (restore was tested into a scratch dir) | **B3/B14** |

## 6. End-state verification

```
Forwarding(0)="http,tcp,127.0.0.1,8080,,80"      # live site forward
Forwarding(1)="ssh,tcp,127.0.0.1,2201,,22"       # kept, blocked by UFW by design
site :8080 -> 200   /app/ -> 200
Nextcloud: installed=true version=35.0.3 maintenance=false
VM2: /swapfile 1024M active, nfs-server active
VM1: /usr/sbin/traceroute, /mnt/labshare mounted, ssh storage -> storage-server
```

Snapshots `B02-fix-pre` and `B02-fix-done` exist on both VMs, so this pass is reversible.

## 7. What I learned

"Warning" was doing two different jobs in the notes: real defects (missing swap, dead forward,
missing tool, untested requirement) and design decisions that look like defects (NAT SSH blocked,
host cannot reach NFS). Separating them mattered — the four real items took minutes to fix, while
"fixing" the design decisions would have weakened the lab. The A10 gap was the most valuable find:
the requirement said "test SSH between the VMs", and every report so far had quietly tested only
host→VM. A maintenance pass is worth doing precisely because it asks "what did the brief require
that no test actually exercised?" rather than "what errors did I see?".
