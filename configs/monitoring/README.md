# B05 — monitoring stack

Prometheus + `node_exporter` + `blackbox_exporter` collect metrics; Grafana renders them.
The stack runs on **NC Server** (`192.168.56.11`), with `node_exporter` also on
**Storage Server** (`192.168.56.12`).

## Layout

| Service | Listener | Exposure |
|---|---|---|
| Grafana | `127.0.0.1:3000` | only through Nginx at `/grafana/` |
| Prometheus | `127.0.0.1:9090` | loopback only |
| blackbox_exporter | `127.0.0.1:9115` | loopback only |
| node_exporter (NC) | `127.0.0.1:9100` | loopback only |
| node_exporter (Storage) | `0.0.0.0:9100` | UFW: only `192.168.56.11` |

Access: <http://192.168.56.11/grafana/> (or the host NAT forward
<http://127.0.0.1:8080/grafana/>). Anonymous access and sign-up are disabled; the
Nginx location also allows only loopback, `192.168.56.0/24` and the VirtualBox
NAT range `10.0.2.0/24`.

## Deploy (on NC Server)

```bash
sudo apt-get update -q
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q prometheus-node-exporter
# NC: loopback only; Storage: 0.0.0.0 + UFW from .11
sudo sed -i 's|^ARGS=.*|ARGS="--web.listen-address=127.0.0.1:9100"|' /etc/default/prometheus-node-exporter
sudo systemctl enable --now prometheus-node-exporter

mkdir -p ~/monitoring
# copy compose.yaml, prometheus.yml, blackbox.yml, grafana/ here
cp .env.example .env && chmod 600 .env   # fill in passwords
docker compose up -d
./create-viewer.sh                       # idempotent read-only viewer account
```

Images are pinned by digest: Grafana OSS 13.0.2, Prometheus 3.16.0,
blackbox_exporter 0.29.1. Bump the digest and the comment together.

Storage Server:

```bash
sudo apt-get update -q
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q prometheus-node-exporter
sudo sed -i 's|^ARGS=.*|ARGS="--web.listen-address=0.0.0.0:9100"|' /etc/default/prometheus-node-exporter
sudo systemctl enable --now prometheus-node-exporter
sudo ufw allow from 192.168.56.11 to any port 9100 proto tcp
```

Nginx (NC): add the `/grafana/` block from `../nginx-labsite.conf`, then
`sudo nginx -t && sudo systemctl reload nginx`.

## What the dashboard shows

`grafana/dashboards/lab-overview.json` (provisioned into the **Lab** folder):

- CPU usage %, memory usage %, disk used % (per mountpoint), load average
- network receive/transmit throughput
- service availability (`probe_success`: site, `/app/`, `/proxy-health`,
  Nextcloud `/status.php`, SSH on both VMs, NFS 2049)
- scrape targets (`up`) and uptime

## Secrets

`~/monitoring/.env` holds `GRAFANA_ADMIN_PASSWORD` and
`GRAFANA_VIEWER_PASSWORD`, mode 600. It is never committed. The repo contains
`.env.example` only. The host copy lives in `secrets.env` (600, gitignored).

For scripting, Grafana 13's `/login` expects JSON:

```bash
curl -s -H 'Content-Type: application/json' \
  -d '{"user":"labviewer","password":"..."}' \
  http://127.0.0.1:3000/grafana/login
```

Form-encoded data returns `400 form-auth.invalid`; this does not affect the
browser UI, which uses the JSON endpoint.

## Verification

```bash
curl -s http://127.0.0.1:9090/-/healthy
curl -s http://127.0.0.1:9115/-/healthy
curl -s http://127.0.0.1:3000/grafana/api/health
curl -s http://127.0.0.1:9090/api/v1/targets | jq '.data.activeTargets[] | {job:.labels.job,instance:.labels.instance,health}'
```

The B05 report records the load test (safe `stress-ng` CPU/memory) and the
dashboard data path.
