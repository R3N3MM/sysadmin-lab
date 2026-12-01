# B05 — Monitoring dashboard with Grafana

**Phase:** B (Server services) · **Difficulty:** Medium · **Date:** 2026-11-30/12-01
**Target:** `nc-server` (`192.168.56.11`) dashboard, monitoring both VMs
**Status:** ✅ Done and verified
**Snapshots:** `B05-pre`, `B05-done` (both VMs)
**Config:** `configs/monitoring/` (compose, Prometheus, Blackbox, Grafana provisioning, dashboard)

---

## 1. Objective

Deploy Grafana on top of a metrics collector, decide what to monitor, build panels for CPU, memory,
disk and service availability, prove they move under safe test load, and keep the dashboard inside
the existing access model (authorised lab users only).

## 2. What is monitored and why

| Layer | Target | Method |
|---|---|---|
| Host resources | `nc-server`, `storage-server` | `node_exporter` 1.7.0 (Ubuntu package) |
| HTTP availability | site `/`, container `/app/`, `/proxy-health`, Nextcloud `/status.php` | `blackbox_exporter` 0.29.1 `http_2xx` |
| TCP availability | SSH on both VMs, NFS `2049` on Storage | `blackbox_exporter` `tcp_connect` |
| Collector health | Prometheus itself | self-scrape |

Monitoring both VMs matters because the lab is a two-node system: if only `nc-server` were
monitored, an NFS or SSH failure on the storage node would be invisible on the dashboard.

## 3. Stack and versions

| Component | Version | Exposure |
|---|---|---|
| Grafana OSS | 13.0.2 (pinned digest) | `127.0.0.1:3000`, published at `/grafana/` by Nginx |
| Prometheus | 3.16.0 (pinned digest) | `127.0.0.1:9090` |
| blackbox_exporter | 0.29.1 (pinned digest) | `127.0.0.1:9115` |
| node_exporter (NC) | 1.7.0 | `127.0.0.1:9100` |
| node_exporter (Storage) | 1.7.0 | `0.0.0.0:9100`, UFW allows only `192.168.56.11` |

Images are pinned by digest rather than `:latest` so a redeploy cannot silently change versions.
Prometheus scrapes every 15 s and keeps 15 days of history.

## 4. Build

1. **Collectors.** Installed `prometheus-node-exporter` on both VMs. NC listens on loopback only;
   Storage listens on all interfaces because Prometheus must reach it across labnet, but UFW
   restricts `9100/tcp` to the NC address. Verified Storage returns `200` to NC and is unreachable
   from elsewhere.
2. **Stack.** `configs/monitoring/compose.yaml` runs Prometheus, blackbox and Grafana with
   `network_mode: host` so each process can bind loopback explicitly. Secrets come from
   `~/monitoring/.env` (600, gitignored); the repo ships `.env.example`.
3. **Data source.** Provisioned as code (`uid: prometheus`, URL `http://127.0.0.1:9090`,
   `isDefault: true`, non-editable in the UI).
4. **Dashboard.** `grafana/dashboards/lab-overview.json` is provisioned into the **Lab** folder:
   - CPU usage % (thresholds at 70/85 %)
   - Memory usage % (`MemAvailable`-based)
   - Disk used % per mountpoint
   - Load average (1 m)
   - Service availability (`probe_success` per probe, UP/DOWN stat)
   - Scrape targets (`up` table)
   - Uptime
   - Network receive/transmit throughput
   - Probe latency
5. **Publishing.** Nginx serves `/grafana/` from `127.0.0.1:3000` with a labnet allowlist and
   websocket upgrade headers; Grafana runs with `serve_from_sub_path=true`.
6. **Users.** `admin` plus `labviewer` (role **Viewer**) created by
   `configs/monitoring/create-viewer.sh`, which is idempotent and reads both passwords from `.env`.

## 5. Verification

### 5.1 Collector and dashboard

```
targets:            10/10 up (node 2, blackbox-http 4, blackbox-tcp 3, prometheus 1)
prometheus:         "Prometheus Server is Healthy."
blackbox:           "Healthy"
grafana:            13.0.2, database ok
datasource:         Prometheus -> http://127.0.0.1:9090 (default)
dashboard:          Lab Overview, 9 panels, uid lab-overview
grafana RSS:        ~179 MB total for the three containers
                    (grafana 129 MB, prometheus 39 MB, blackbox 10 MB)
```

### 5.2 Access control

| Check | Result |
|---|---|
| `http://192.168.56.11/grafana/` unauthenticated | `302` to `/grafana/login` |
| `GET /grafana/api/admin/users` unauthenticated | `401` |
| Viewer session on `/api/dashboards/uid/lab-overview` | `200` |
| Viewer session on an admin route | `404`/denied (no admin capability) |
| Direct `:3000`, `:9090`, `:9100` from Storage Server | connection blocked |
| Direct `:9100` on Storage from NC | `200` (intended scrape path) |
| Nginx allowlist | loopback, `192.168.56.0/24`, VirtualBox NAT `10.0.2.0/24`; deny all |
| Anonymous access / sign-up | disabled |
| Login through Nginx (`labviewer`, JSON login) | `{"message":"Logged in"}` |

Defence in depth: UFW (no dashboard/metric ports opened) → Nginx allowlist → Grafana login →
Viewer role (read-only). No single control is trusted alone.

### 5.3 Load test (safe, self-limiting)

| Test | Command (on NC) | Observed |
|---|---|---|
| CPU | `stress-ng --cpu 2 --timeout 60s` | **100 %** on `nc-server`, Storage stayed ~3 %; back to 3–4 % after |
| Memory | `stress-ng --vm 1 --vm-bytes 1G --vm-keep --timeout 20s` | memory panel **49 %**, `MemAvailable` min **1981 MiB**; back to 22 % |
| Availability during load | `curl http://127.0.0.1/` while CPU pinned | `200` — dashboard monitoring did not affect the service |
| Grafana data path | query via Grafana datasource proxy vs Prometheus API | identical value (54 % vs 54 %) |

The same numbers are still visible in Prometheus history, which proves the panel is backed by real
collected data rather than a live-only query:

```
max_over_time(node_load1[48h])                     nc-server 1.76   storage 0.77
max CPU over 48h                                   nc-server 83 %   storage 58 %
min node_memory_MemAvailable_bytes over 48h        nc-server 1981 MiB
```

### 5.4 Persistence

`systemctl restart docker` → all three containers came back automatically
(`restart: unless-stopped`), listeners returned on loopback, Grafana reported `13.0.2`, and
`10/10` targets were `up` again. The Nextcloud stack and the site also recovered (`200`/`200`,
`maintenance=false`).

## 6. Access model in one line

Only lab-network clients can reach `/grafana/`, and they still need a Grafana login; the viewer
account can read the dashboard but cannot change users, datasources or dashboards.

## 7. Files

| File | Purpose |
|---|---|
| `configs/monitoring/compose.yaml` | Prometheus + blackbox + Grafana, digest-pinned |
| `configs/monitoring/prometheus.yml` | scrape jobs and labnet targets |
| `configs/monitoring/blackbox.yml` | HTTP/TCP probe modules |
| `configs/monitoring/grafana/provisioning/` | datasource + dashboard provider |
| `configs/monitoring/grafana/dashboards/lab-overview.json` | the 9-panel dashboard |
| `configs/monitoring/create-viewer.sh` | idempotent Viewer account |
| `configs/monitoring/README.md` | deploy and verification runbook |
| `configs/nginx-labsite.conf` | live `/grafana/` block with allowlist |
| `configs/lab-backup.sh` | backup retry hardening (found during B05 verification) |

## 8. What I learned

The collector is the easy half. The parts that actually needed care were access (four independent
controls, each verified from the other VM), reproducibility (digests, provisioned dashboards, a
scripted viewer account), and honesty about what a metric means: "memory used" built on
`MemAvailable` barely moves under a small allocation because Linux reclaims cache, so the load test
has to be strong enough and the panel has to be explained. A dashboard that is only reachable
through a proxy also has to be tested *through* that proxy — a `200` on loopback proved nothing.
