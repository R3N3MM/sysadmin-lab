# A07 — Configure a firewall (UFW)

**Phase:** A (Fundamentals) · **Difficulty:** Medium · **Date:** 2026-11-24
**Target:** `nc-server` (192.168.56.11) · **Status:** ✅ Done and verified
**Snapshots:** `A07-pre`, `A07-done`

---

## 1. Objective

Put a host firewall on VM1 that allows only what the lab actually needs — SSH from the private
network and the two web ports — and prove, with both connection tests and kernel log lines, that
everything else is rejected. Then leave the admin tooling working through the new rules.

## 2. Final rule set

`ufw status verbose`:

```
Status: active
Logging: on (low)
Default: deny (incoming), allow (outgoing), deny (routed)
New profiles: skip

To                         Action      From
--                         ------      ----
22/tcp                     ALLOW IN    192.168.56.0/24            # SSH from labnet only
80/tcp                     ALLOW IN    Anywhere                   # lab site
8081/tcp                   ALLOW IN    Anywhere                   # containerised site
80/tcp (v6)                ALLOW IN    Anywhere (v6)              # lab site
8081/tcp (v6)               ALLOW IN    Anywhere (v6)              # containerised site
```

Commands used:

```bash
ufw default deny incoming
ufw default allow outgoing
ufw allow from 192.168.56.0/24 to any port 22 proto tcp comment "SSH from labnet only"
ufw allow 80/tcp comment "lab site"
ufw allow 8081/tcp comment "containerised site"
ufw logging low
ufw --force enable
```

| Choice | Why |
|---|---|
| `deny incoming` + `allow outgoing` | default-deny is the only defensible baseline; servers initiate almost nothing |
| SSH limited to `192.168.56.0/24` | management should come from the lab segment, not from anywhere |
| `80` open to any source | the site must be reachable from the host through the NAT forward |
| `8081` open to any source | same reason; it is the containerised site (A06) |
| `deny routed` (default) | the VM is not a router; prevents accidental forwarding |
| `logging low` | blocks are logged, rate-limited, without flooding the disk |

`ufw show added` records the same rules in the exact order they were added, which is what
`ufw` replays on boot.

## 3. Verification: allowed paths

| Test | From | Result |
|---|---|---|
| `curl http://192.168.56.11` | host | **200** |
| `curl http://192.168.56.11:8081` | host | **200** (temporary listener on 8081) |
| `curl http://127.0.0.1:8080` | host | **200** (NAT forward → VM port 80) |
| `ssh labadmin@192.168.56.11` | host | `nc-server`, `SSH_LABNET_OK` |

The NAT case is important: VirtualBox rewrites the source to `10.0.2.2`, but because `80` is open to
**any** source the forward still works. Port 22 is different (see next section).

## 4. Verification: blocked paths

| Test | From | Result |
|---|---|---|
| `nc -z 192.168.56.11 3306` | host | **blocked** — no connection, then timeout |
| `ssh -p 2201 labadmin@127.0.0.1` (NAT SSH) | host | `Connection to 127.0.0.1 port 2201 timed out` |

### Kernel log evidence (`/var/log/ufw.log`)

Blocked MySQL attempt, arriving over labnet:

```
[UFW BLOCK] IN=enp0s8 ... SRC=192.168.56.1 DST=192.168.56.11 ... PROTO=TCP SPT=41390 DPT=3306 ... SYN
```

Blocked SSH attempt, arriving through the VirtualBox NAT forward:

```
[UFW BLOCK] IN=enp0s3 ... SRC=10.0.2.2 DST=10.0.2.15 ... PROTO=TCP SPT=42130 DPT=22 ... SYN
```

14 `UFW BLOCK` lines were produced by the tests. Notably **zero `UFW ALLOW` lines**: UFW's
`low` logging does not log accepted traffic by default, so absence of ALLOW lines is expected and
not evidence of a problem — the 200 responses are the proof that allowed paths work.

## 5. The trap: NAT-forwarded SSH

The rule `22/tcp from 192.168.56.0/24` is correct, but the host's NAT forward
`127.0.0.1:2201 → VM1:22` does **not** arrive from `192.168.56.1`. VirtualBox's NAT engine
rewrites the source to `10.0.2.2`, so from UFW's point of view the connection comes from the NAT
network — and is denied. That is exactly the `DPT=22 SRC=10.0.2.2` log line above.

Consequences and handling:

- Admin path moved to labnet: `ssh nc` now means `labadmin@192.168.56.11:22`.
- `scripts/lab.sh` gained `NET_MODE` (`LAB_NET`, default `1`), `vm_host()` and `vm_port()`; with
  labnet it uses port 22, with `LAB_NET=0` it falls back to the old `127.0.0.1:2201/2202` forwards.
- `~/.ssh/config` now has `nc` / `storage` on the labnet IPs and `nc-nat` / `storage-nat` for the
  NAT forwards (kept for reference, expected to be blocked on VM1 until a rule is added).
- A ControlMaster session over labnet was opened **before** enabling UFW and closed afterwards, so
  a mistake would have cost seconds instead of console access.

If NAT SSH were ever needed again, the narrow fix is one rule — e.g.
`ufw allow from 10.0.2.0/24 to any port 22 proto tcp` — with the understanding that it also allows
anything else arriving through NAT, which is why labnet was preferred.

## 6. Tooling changes

| File | Change |
|---|---|
| `scripts/lab.sh` | `NET_MODE`/`LAB_NET`, `vm_host()`, `vm_port()`; SSH/SCP/sudo all go through labnet by default |
| `~/.ssh/config` | `nc`, `storage` → labnet `:22`; new `nc-nat`, `storage-nat` aliases |

Verified after the change: `lab.sh ssh/sudo/scp` work on VM1 and VM2, and `LAB_NET=0` fails on VM1
exactly as designed.

## 7. Cleanup and state

- Temporary test listeners removed: `python3 -m http.server 8081` and `/tmp/listen.py 3306` are gone
  (`ss` clean; host curl returns connection refused / 000).
- ControlMaster `/tmp/lab-nc-net.sock` exited and removed.
- Site still serving: `:80` 200 direct and `:8080` 200 through NAT.
- UFW enabled at boot (`Firewall is active and enabled on system startup`).

**Rollback:** `ufw disable` (immediate, non-persistent) or `ufw reset` (clears rules) from the
labnet path, or revert to snapshot `A07-pre`.

## 8. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | First safety-session attempt failed with `Permission denied (publickey)` | connected to the bare IP without a user, so ssh tried `renemoralesmartinez` | used `labadmin@192.168.56.11` |
| 2 | NAT SSH to port 2201 stopped working after enabling UFW | VirtualBox NAT rewrites the source to `10.0.2.2`; rule only allows `192.168.56.0/24` | by design — moved admin to labnet and taught `lab.sh` about it (`ISSUES.md` #12) |
| 3 | `pkill -f "http.server 8081"` over SSH killed the remote shell before it printed anything | the remote command line itself contained the pattern | re-checked with `ss`, then killed the surviving PID explicitly (`ISSUES.md` #13) |
| 4 | `ufw status` shows no `ALLOW` log lines | `logging low` logs blocked traffic only | treated 200 responses as the proof; raised logging only when debugging |

## 9. What I learned

A firewall rule is only as correct as the packet it actually sees. The rule "SSH from the lab subnet"
looked right on paper, yet it silently broke the NAT path because the NAT engine rewrites the source
address to `10.0.2.2` — the log line `DPT=22 SRC=10.0.2.2` was the only place that truth appeared.
So the habit worth keeping is: after every firewall change, verify each path **from the outside** and
read the kernel log when something fails; the log states the real source, port and interface, which is
more trustworthy than any assumption about topology. Two smaller lessons: UFW is a front end (here to
nftables), so `ufw` rules and `iptables`/`nft` listings describe the same thing at different levels;
and `pkill -f` is dangerous even remotely, because the matching string can be part of the very shell
running it — kill by PID instead. Finally, keeping the change behind a snapshot plus an already-open
control session turned a potentially lockout-grade operation into a reversible one.
