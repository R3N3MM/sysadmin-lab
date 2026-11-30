# B2 — Configure shared storage between two VMs

**Phase:** B (Applied) · **Module:** WM-02 · **Difficulty:** Medium · **Date:** 2026-11-27
**Targets:** `storage-server` (server, 192.168.56.12) → `nc-server` (client, 192.168.56.11)
**Status:** ✅ Done and verified · **Snapshots:** `B02-pre`, `B02-done` on both VMs

---

## 1. Objective

Share a directory from VM2 with VM1 over the private lab network, with real ownership and
permissions, restricted so the share is not reachable from outside the lab, and proven to survive
reboots on both ends.

## 2. Design

**NFSv4** was chosen over Samba: both machines are Linux, NFSv4 needs a single TCP port (2049),
and it carries Unix uid/gid natively — which is exactly what "verify ownership and permissions"
needs to demonstrate.

```
nc-server (client)                         storage-server (server)
/mnt/labshare  ──── NFSv4 TCP 2049 ────>  /srv/labshare
   fstab entry                             root:labshare (gid 2001), mode 2770 (setgid)
                                           export: 192.168.56.11(rw,sync,no_subtree_check,root_squash)
                                           UFW: 2049/tcp from 192.168.56.11 only
```

| Decision | Reason |
|---|---|
| Fixed **gid 2001** `labshare` on both VMs | NFS sends numeric IDs; a matching gid is what makes group access work |
| Directory mode **2770** (setgid) | group write for the team, nothing for "other"; new files inherit gid 2001 |
| `root_squash` | root on the client is mapped to `nobody` on the server — no root-owned files over NFS |
| Export limited to `192.168.56.11` | the export itself refuses other clients, independent of the firewall |
| UFW `2049` from `.11` only (not the whole subnet) | the host (`.1`) and VM2's own NAT side cannot touch NFS |
| NFSv4 with `vers=4.2`, no port 111 opened | v4 needs no rpcbind; proves the minimal rule set works |
| `_netdev,noatime` in fstab | mount waits for the network; `noatime` reduces needless writes |

## 3. Server side (VM2)

```bash
apt-get install -y nfs-kernel-server
groupadd -g 2001 labshare && usermod -aG labshare labadmin
mkdir -p /srv/labshare && chown root:labshare /srv/labshare && chmod 2770 /srv/labshare
mkdir -p /etc/exports.d
echo "/srv/labshare 192.168.56.11(rw,sync,no_subtree_check,root_squash)" \
  > /etc/exports.d/labshare.exports
exportfs -ra && systemctl enable --now nfs-server
```

`exportfs -v`:

```
/srv/labshare  192.168.56.11(sync,wdelay,hide,no_subtree_check,sec=sys,rw,secure,root_squash,no_all_squash)
```

Firewall:

```bash
ufw default deny incoming
ufw default allow outgoing
ufw allow from 192.168.56.0/24 to any port 22 proto tcp comment "SSH from labnet"
ufw allow from 192.168.56.11 to any port 2049 proto tcp comment "NFSv4 from nc-server only"
ufw --force enable
```

A ControlMaster session over labnet was opened before enabling UFW and closed afterwards.

## 4. Client side (VM1)

```bash
apt-get install -y nfs-common
mkdir -p /mnt/labshare
mount -t nfs4 -o vers=4.2 192.168.56.12:/srv/labshare /mnt/labshare
echo "192.168.56.12:/srv/labshare /mnt/labshare nfs4 defaults,_netdev,noatime,vers=4.2 0 0" >> /etc/fstab
systemctl daemon-reload
```

`findmnt`:

```
SOURCE                   TARGET        FSTYPE  OPTIONS
192.168.56.12:/srv/labshare /mnt/labshare nfs4  rw,noatime,vers=4.2,rsize=262144,wsize=262144,
                                                 hard,proto=tcp,sec=sys,clientaddr=192.168.56.11
```

## 5. Verification

| Test | Result |
|---|---|
| Write as `labadmin` (in `labshare`) | created `from-vm1.txt` + `teamdir/` |
| Read from the server | content matches exactly |
| Ownership on server | `1000:2001` — uid/gid preserved across NFS |
| setgid inheritance | `teamdir` created as `drwxrwsr-x 1000 2001` |
| Non-member `alice` writes | **Permission denied** (exit 2) |
| Non-member `alice` reads | **Permission denied** (exit 1) |
| Reboot client VM1 | SSH back in ~15 s; `/mnt/labshare` remounted from fstab, file readable |
| Restart `nfs-server` on VM2 | service active, export unchanged, client still reads |
| TCP 2049 from host (`.1`) | **blocked** — cannot open socket |
| SSH to VM2 from host | still works (`SSH_OK`) |

Firewall evidence:

```
[UFW BLOCK] IN=enp0s8 ... SRC=192.168.56.1 DST=192.168.56.12 ... PROTO=TCP SPT=54650 DPT=2049 ... SYN
```

The share now contains a `README.txt` describing the export; the throwaway test files were removed.

## 6. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | `/etc/exports.d/labshare.exports: No such file or directory` | the directory does not exist on this Ubuntu install until something creates it | `mkdir -p /etc/exports.d`, then wrote the export (`ISSUES.md` #20) |
| 2 | `nc -z` from the host printed nothing | the connection is dropped, so `nc` waited for its timeout | verified with `/dev/tcp` + the `UFW BLOCK` log line instead of relying on `nc` output |
| 3 | `labadmin` did not have `labshare` in existing sessions | group membership applies to new logins | used fresh `ssh` sessions for the write tests (each `lab.sh ssh` is a new session) |

## 7. Rollback

```bash
# client
umount /mnt/labshare && sed -i '/labshare/d' /etc/fstab

# server
rm /etc/exports.d/labshare.exports && exportfs -ra
systemctl disable --now nfs-server
# optional: remove package + dir
```

Or restore `B02-pre` on either VM (both were snapshotted before the change).

## 8. What I learned

Shared storage is a permissions problem wearing a network disguise. The mount succeeded on the
first try, but that proves almost nothing: what mattered was that the numeric **gid 2001** matched
on both sides, that the setgid bit made new files inherit the group, and that a user outside the
group got `Permission denied` on both read and write. `root_squash` is the other half of the story —
without it, root on the client would silently create root-owned files on the server. On the network
side, NFSv4 needing only TCP 2049 let me keep the firewall to a single client-IP rule with no
rpcbind exposure, and the reboot test (mount returns from fstab in ~15 s) is what turns "it works
now" into "it works after the machine restarts". Finally, `nc -z` is a poor tool against a dropping
firewall: the kernel log was the honest witness.
