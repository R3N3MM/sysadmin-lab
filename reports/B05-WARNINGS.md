# B05 — potential issues and fixes

**Date:** 2026-12-01 · **Scope:** issues found while building, testing and hardening B05
**Snapshots:** `B05-pre`, `B05-done` (both VMs)

---

## 1. Why this pass

B05 worked end to end, but the build exposed reproducibility gaps, Grafana 13 API differences, and
one real backup failure that was unrelated to B05 yet was found by the B05 verification sweep. This
pass fixes what can be fixed, documents the deliberate choices, and records the single observation
that could not be reproduced.

## 2. Fixed

| # | Issue | Fix | Verification |
|---|---|---|---|
| 1 | Images ran as `:latest`, so a redeploy could silently change Prometheus/Grafana/blackbox versions | Pinned by digest: Grafana OSS 13.0.2, Prometheus 3.16.0, blackbox_exporter 0.29.1, with the version in a comment beside each digest | `docker compose ps` shows every container running by `@sha256:` digest; health endpoints report the pinned versions |
| 2 | Scripted login returned `400 form-auth.invalid` for both the admin and the viewer | Grafana 13's `/login` expects **JSON** (`{"user":...,"password":...}`) | Admin and viewer JSON logins returned `{"message":"Logged in"}`; documented in `configs/monitoring/README.md` |
| 3 | `create-viewer.sh` failed with `412 already exists`: `GET /api/admin/users` returns `404` in this build, so the account lookup found nothing | Look the account up in `/api/org/users` (`userId`), reset the password with `PUT /api/admin/users/:id/password`, enforce the role with `PATCH /api/org/users/:id` (a `PUT` returns `404`) | Two consecutive `./create-viewer.sh` runs both returned `200` for password and role — the script is idempotent, and the account is `labviewer` / **Viewer** |
| 4 | `lab.sh scp nc … ~/monitoring/.env` tried to write `/home/<host-user>/monitoring/.env` | `scp` can resolve a remote `~` against the local home; remote destinations must be absolute | Re-ran with `/home/labadmin/monitoring/.env`; documented the rule in `scripts/README.md` |
| 5 | The memory panel did not move under `stress-ng --vm-bytes 512M` (36 % → 37 %) | The panel is availability-based (`MemAvailable`), and Linux reclaims page cache rather than reducing availability; a non-kept allocation is also freed immediately | Repeated with `--vm-bytes 1G --vm-keep`: 49 %, `MemAvailable` minimum 1981 MiB, back to 22 %. The metric's meaning is documented in the report |
| 6 | `lab-backup.service` failed once (2026-12-01 05:26) at `refreshing config/config.php after maintenance mode`, the first run after the clock jumped a day and Docker restarted | Added bounded retries (3 attempts, 5 s apart) around the DB dump, the volume read and the config refresh. Each extraction clears its target first, so a retry cannot leave a half-written file behind | Two full runs succeeded (121 MB, 218 files, 139 tables, 165 data files), Nextcloud left `maintenance=false`, `0` failed units. The retry helper was unit-tested for recover-after-2-failures and give-up-after-3 |

## 3. Accepted by design

| # | Item | Why |
|---|---|---|
| 7 | `node_exporter` on Storage listens on `0.0.0.0:9100`, not loopback | Prometheus runs on a different host, so the exporter must accept labnet connections. UFW allows `9100/tcp` only from `192.168.56.11`; from any other address the port is closed |
| 8 | The provisioned dashboard is read-only in the UI (`editable:false`, `allowUiUpdates:false`) | The dashboard is code. UI edits would be overwritten by the next provision cycle anyway; the repo is the source of truth |
| 9 | `docker compose down -v` would erase Prometheus history and Grafana users | Datasource and dashboard are provisioned from the repo and `create-viewer.sh` restores the viewer, but 15 days of metrics would be lost. Documented; normal restarts keep both named volumes |
| 10 | `GF_SERVER_ROOT_URL` is the labnet address (`http://192.168.56.11/grafana/`) | The supported entry point is labnet. The host NAT entry (`http://127.0.0.1:8080/grafana/`) also works because the lab host can reach `192.168.56.11` for assets |
| 11 | The viewer account is a shared read-only login | It has the minimum role needed to view the dashboard and cannot change anything; per-person accounts would add no security on a two-user lab network |
| 12 | No alerting rules | B05 asks for a dashboard. Alert routing needs a notification channel and belongs to a later hardening step; the `probe_success`/`up` panels already make outages visible |

## 4. Monitored, not reproducible

| # | Observation | Action |
|---|---|---|
| 13 | One `ss` sample immediately after a Docker daemon restart showed Grafana on `0.0.0.0:3000` instead of `127.0.0.1:3000` | Could not reproduce: 30 one-second samples across a fresh `systemctl restart docker`, plus 20 samples across a Grafana restart, all showed `127.0.0.1:3000` only. Recorded rather than "fixed", because the blast radius is nil anyway: UFW opens no dashboard port, and Nginx's allowlist plus the Grafana login sit in front. Re-check with `ss -ltnp \| grep 3000` after any future Docker upgrade |

## 5. End-state verification

```
LUKS:         labcrypt locked, /mnt/secure not mounted
site / app:   200 / 200
Nextcloud:    installed=true maintenance=false, 35.0.3
NFS:          /mnt/labshare mounted, share readable
monitoring:   3/3 containers up, 10/10 scrape targets up, Grafana 13.0.2 database ok
dashboard:    Lab Overview, 9 panels; viewer 200, viewer admin route denied
listeners:    127.0.0.1:{3000,9090,9100,9115}; storage 9100 firewalled to .11
backup:       lab-20261201-055533.tar.gz, 121 MB, 218 files, sha256 sidecar written
failed units: 0 (both VMs)
snapshots:    NC and Storage B05-pre -> B05-done
```

## 6. What I learned

Two of these were real defects and the rest were assumptions worth testing. Pinning images is
cheap insurance against a "working" stack that changes under you. API differences between Grafana
major versions broke the automation long before the human UI, and the only reliable way to find
that was to run the script twice. And the backup failure is the best reminder of the pass: the bug
was not in B05 at all — it appeared only because verification looked at the whole system, not just
the thing being built.
