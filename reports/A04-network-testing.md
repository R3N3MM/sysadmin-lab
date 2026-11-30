# A04 — Network testing: DNS, IP, ping, routing, ports

**Phase:** A (Fundamentals) · **Difficulty:** Easy · **Date:** 2026-11-24
**Targets:** host `pop-os` (192.168.1.111) and `nc-server` (192.168.56.11)
**Status:** ✅ Done and verified · **Snapshots:** `A04-pre`, `A04-done`
**Raw captures:** `artifacts/A04-vm1.txt`, `artifacts/A04-host.txt`, `artifacts/A04-dns-break.txt`

---

## 1. Objective

Map how the lab actually reaches the network — addresses, routes, resolver chain, name records,
latency paths, listening sockets — and then prove the difference between "the network is broken" and
"DNS is broken" by breaking DNS on purpose and restoring it.

## 2. Topology as observed

```
host pop-os  192.168.1.111/24  default via 192.168.1.1 (Wi-Fi wlo1, DHCP)
   │  DNS: systemd-resolved stub 127.0.0.53 -> 192.168.1.1 (router) -> ISP
   │  7 docker bridges 172.17-172.23.0.1 (unrelated to the lab)
   │
   └── vboxnet0 192.168.56.1/24 (host-only "labnet", no DHCP)
          ├── nc-server      192.168.56.11/24   NAT 10.0.2.15/24 via 10.0.2.2
          └── storage-server 192.168.56.12/24   NAT 10.0.2.15/24 via 10.0.2.2
```

VM1 has two paths: `enp0s8` (labnet, static, no default route) and `enp0s3` (NAT, DHCP,
`10.0.2.15`, default gateway `10.0.2.2`, DNS `10.0.2.3` = VirtualBox's NAT DNS proxy).

## 3. Addresses and routes

`ip -brief addr` (VM1):
```
enp0s3  UP  10.0.2.15/24 + IPv6 fd17:625c:f037:2:.../64 + fe80::/64
enp0s8  UP  192.168.56.11/24 + fe80::a00:27ff:fe37:c32e/64
```

`ip route` (VM1):
```
default via 10.0.2.2 dev enp0s3 proto dhcp src 10.0.2.15 metric 100
10.0.2.0/24 dev enp0s3  proto kernel scope link src 10.0.2.15
10.0.2.2   dev enp0s3  proto dhcp scope link
10.0.2.3   dev enp0s3  proto dhcp scope link
192.168.56.0/24 dev enp0s8 proto kernel scope link src 192.168.56.11
```

**What it means:** exactly one default route (internet only via NAT), and the only route to the lab
subnet is the directly-connected `enp0s8`. Traffic to `192.168.56.12` never touches the NAT adapter —
that is why the private network is genuinely private.

Host routes: `default via 192.168.1.1 dev wlo1` plus the Docker bridges; `192.168.56.0/24` is
reachable because `vboxnet0` carries the host's `192.168.56.1`.

## 4. Resolver chain (`resolvectl status`)

| Where | Stub | Upstream | Notes |
|---|---|---|---|
| VM1 | `127.0.0.53` | `10.0.2.3` (+ IPv6 `fd17:…::3`) | VirtualBox NAT DNS proxy |
| Host | `127.0.0.53` | `192.168.1.1` | home router, DHCP-provided |

Applications talk to the local stub; `resolvectl` shows the *per-link* servers and which one is
currently default. `dig` reporting `SERVER: 127.0.0.53#53` is normal — it is asking the stub, not
the internet directly.

## 5. DNS records: A, AAAA and MX for three domains

| Domain | A (IPv4) | AAAA (IPv6) | MX |
|---|---|---|---|
| example.com | `172.66.147.243`, `104.20.23.154` | `2606:4700:10::6814:179a`, `2606:4700:10::ac42:93f3` | `0 .` (null MX — explicitly accepts no mail) |
| ubuntu.com | `185.125.190.20/21/29` | `2620:2d:4000:1::26/27/28` | `10 mx.ubuntu.com.` |
| wikipedia.org | `208.80.154.224` | `2620:0:860:ed1a::1` | `10 mx-in1001.wikimedia.org.`, `10 mx-in2001.wikimedia.org.` |

**What it means**

- **A** is how almost all IPv4 clients reach the site; multiple records = load spreading/failover.
- **AAAA** is the IPv6 equivalent. The lab has no global IPv6 route (NAT is IPv4), so these answers are
  returned but not actually usable from the VMs — a classic "IPv6 is advertised but not routed" trap.
- **MX** is where mail for the domain goes, with a preference number (lower = preferred). `example.com`
  publishing `0 .` is deliberate: it says "this domain accepts no email", which prevents backscatter.

Query time was 1–6 ms for cached/close answers and ~174 ms for the wikipedia MX (cold, far), which
itself is a useful signal: DNS latency varies by record and cache state, not by "internet speed".

## 6. Reachability

| Target | From | Result | Interpretation |
|---|---|---|---|
| `192.168.56.12` (VM2) | VM1 | 3/3, 0 %, ~0.9 ms, ttl 64 | same L2 segment, direct, no router hop |
| `192.168.56.1` (lab gateway) | VM1 | 3/3, 0 %, ~0.29 ms | host's host-only interface |
| `8.8.8.8` | VM1 | 3/3, 0 %, ~3.4 ms, ttl 117 | NAT → host → ISP; low RTT because the ISP peers locally |
| `8.8.8.8` | host | 3/3, 0 %, ~2.7 ms | same path, confirms VM NAT adds ~0.5 ms |
| `ubuntu.com` (by name) | VM1 | 2/2, 0 %, ~160 ms | resolved first, then ICMP; 160 ms = real distance to Canonical's cache |
| `192.168.56.11` | host | 3/3, 0 %, ~0.37 ms | host-only path works in the reverse direction too |

TTL 64 on lab pings = no router decrement (same subnet). TTL 117 on 8.8.8.8 = ~11 hops, consistent
with the tracepath below.

## 7. Path to the internet (`tracepath -m 8 1.1.1.1`)

```
1: _gateway            0.3 ms      (10.0.2.2 — VirtualBox NAT)
2: _gateway            1.4 ms      (still the NAT/host boundary)
3: no reply                        (ISP drops ICMP TTL-exceeded — very common)
4: 196.41.223.6        4.0 ms      (South African ISP edge)
5: 41.193.14.49        2.8 ms      (ISP core)
6: cloudflare.ixp.joburg 4.0 ms    (Cloudflare at the Johannesburg IX)
7: 197.234.240.3       2.5 ms
8: no reply
```

**What it means:** traffic leaves via NAT, crosses the local ISP, and hands off to Cloudflare at the
Johannesburg internet exchange — hence single-digit milliseconds to `1.1.1.1`/`8.8.8.8` while
`ubuntu.com` (London/Frankfurt caches) costs ~160 ms. Hops showing "no reply" are not failures; many
routers simply do not answer TTL-expired probes.

## 8. Listening ports (`ss -tulpn`, VM1)

| Proto | Local address | Process | Meaning |
|---|---|---|---|
| tcp | `0.0.0.0:22`, `[::]:22` | `sshd` | SSH management (restricted later by UFW/fail2ban) |
| tcp | `0.0.0.0:80`, `[::]:80` | `nginx` (3 workers) | A02 lab site |
| tcp/udp | `127.0.0.53:53`, `127.0.0.54:53` | `systemd-resolve` | local DNS stub (loopback only — not exposed) |
| udp | `10.0.2.15:68` | `systemd-network` | DHCP client on the NAT adapter |

Host side, `ss` shows `127.0.0.1:2201/2202` (VBox SSH forwards), `127.0.0.1:8080` (VBox site forward)
and `127.0.0.1:8081` (reserved for A06). Only loopback is bound, so nothing is exposed to the Wi-Fi LAN.

`curl -I https://ubuntu.com` → `HTTP/2 200`, `server: nginx/1.14.0 (Ubuntu)`, `content-type:
text/html`, `content-length: 195406`. **What it means:** TCP 443 + TLS + HTTP/2 all work end to end;
`-I` sends HEAD, so no body is transferred — a cheap way to prove reachability and see server headers.

## 9. Deliberate failure: wrong DNS server

Break: `resolvectl dns enp0s3 192.0.2.1` (TEST-NET-1 — a reserved address that never answers),
then `resolvectl flush-caches`.

| Stage | Command | Observed |
|---|---|---|
| before | `dig +short example.com` | `172.66.147.243`, `104.20.23.154` |
| break | `resolvectl status` | `DNS Servers: 192.0.2.1` (stub still on `127.0.0.53`) |
| symptom | `dig example.com` | `communications error to 127.0.0.53#53: timed out`, `no servers could be reached` |
| symptom | `nslookup ubuntu.com` | three timeouts, `no servers could be reached` |
| symptom | `ping example.com` | `Temporary failure in name resolution` |
| symptom | `curl https://ubuntu.com` | `curl: (28) Resolving timed out after 5072 milliseconds` |
| **diagnosis** | `ping 1.1.1.1` (raw IP) | **2/2, 0 %, 2 ms — routing is fine** |
| restore | `resolvectl revert enp0s3` | `DNS Servers: 10.0.2.3 fd17:…::3` |
| after | `dig +short example.com` | answers return; `curl` → `200` |

**The decisive test:** if name resolution fails but a raw IP answers, the network path is healthy and
only DNS is broken. That one ping separates "no internet" from "no DNS", and it is the first thing to
run in a real outage. The fix here was transient and non-persistent (`resolvectl` writes no files), so
a reboot would also have restored it — which is exactly why the *wrong* fix (editing
`/etc/resolv.conf`) would have been less safe.

## 10. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | After `resolvectl revert`, the very first `dig` still timed out | link DNS config is re-applied asynchronously after revert; the first query raced it | second query returned normally; no action needed (monitoring would warm the cache or retry) |
| 2 | `traceroute` not installed on VM1 | minimal server seed | used `tracepath` (same purpose, installed by default) |

## 11. What I learned

The most useful network tool is not `ping` — it is the **order** in which you run things. Breaking DNS
produced four scary-looking errors (`dig` timeout, `nslookup` timeout, "Temporary failure in name
resolution", curl error 28) that all looked like "the server has no internet", yet one `ping 1.1.1.1`
proved the network was perfectly healthy and the fault was a single wrong resolver address. I also saw
that the resolver is a chain (app → stub `127.0.0.53` → per-link upstream → ISP), so changing the
upstream behind the stub is enough to break everything while the stub itself still answers instantly.
On the routing side, the tracepath explained the numbers: same-subnet pings have ttl 64 and sub-
millisecond RTT, internet pings lose 11 TTLs, and local peering makes 8.8.8.8 faster than a website
160 ms away. Finally, `ss -tulpn` is the honest answer to "what is this server exposing" — and today it
showed only 22 and 80, with DNS bound to loopback where it belongs.
