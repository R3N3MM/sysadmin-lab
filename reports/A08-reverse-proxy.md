# A08 — Set up a reverse proxy

**Phase:** A (Fundamentals) · **Difficulty:** Medium · **Date:** 2026-11-26
**Target:** `nc-server` (192.168.56.11) · **Status:** ✅ Done and verified
**Snapshots:** `A08-pre`, `A08-done`

---

## 1. Objective

Put Nginx in front of the containerised site so that (a) the container is not exposed directly,
(b) the URL stays on one port, and (c) the proxy is the only path to the backend. Then prove the
proxy forwards correctly, adds the right headers, and fails cleanly when the backend is down.

## 2. Before / after

```
BEFORE (A06)                                AFTER (A08)
host 8081 ─┐                                host 80 ──────────────┐
VM  :8081 ─┴─> container :80                VM  :80 nginx ──┬── /        static /var/www/labsite
                                            │                └── /app/ ──> 127.0.0.1:8081 container:80
                                            └─ 8081 no longer published
```

| Item | Before | After |
|---|---|---|
| Container publish | `0.0.0.0:8081->80/tcp` | `127.0.0.1:8081->80/tcp` |
| Public path to container | direct `:8081` | only `http://<vm>/app/` via Nginx |
| UFW rule for 8081 | `allow 8081/tcp` | **removed** (no longer needed) |
| Static site | `/` | `/` (unchanged) |

## 3. Nginx configuration

`configs/nginx-labsite.conf` (installed as `/etc/nginx/sites-available/labsite`):

```nginx
upstream labsite_app {
    server 127.0.0.1:8081;
    keepalive 8;
}

server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name 192.168.56.11 localhost _;

    root /var/www/labsite;
    index index.html;

    location / {
        try_files $uri $uri/ =404;          # A02 static site
    }

    location = /app {
        return 301 /app/;                   # avoid a 404 on the bare path
    }

    location /app/ {
        proxy_pass http://labsite_app/;     # trailing slash strips /app
        proxy_http_version 1.1;
        proxy_set_header Connection        "";
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_connect_timeout 3s;
        proxy_read_timeout    10s;
        add_header X-Lab-Proxy "nc-server/nginx" always;
    }

    location = /proxy-health {
        access_log off;
        default_type text/plain;
        return 200 "proxy-ok\n";
    }
}
```

Design notes:

- **Trailing slash on `proxy_pass`** is the rewrite: `/app/x` becomes `/x` at the backend, so the
  container needs no knowledge of the `/app` prefix.
- **`keepalive 8`** + `proxy_http_version 1.1` + `Connection ""` reuses upstream connections instead
  of opening a TCP connection per request.
- **`X-Real-IP` / `X-Forwarded-For`** preserve the client address; verified below in the container log.
- **`proxy_connect_timeout 3s`** keeps a dead backend from hanging the browser for the OS timeout.
- **`add_header ... always`** also applies to error responses, which makes it obvious that Nginx,
  not Docker, produced a 502.

## 4. What changed on the host and VM

```bash
# container: publish on loopback only, restart with the VM
docker run -d --name labsite --restart unless-stopped -p 127.0.0.1:8081:80 labsite:1.0

# config: keep the A02 file for rollback, validate before reload
cp -a /etc/nginx/sites-available/labsite /root/labsite.a02.bak
install -m 644 -o root -g root /tmp/nginx-labsite.conf /etc/nginx/sites-available/labsite
nginx -t && systemctl reload nginx

# firewall: the direct container port is gone
ufw delete allow 8081/tcp
```

`nginx -t` → `syntax is ok` / `test is successful`; `systemctl is-active nginx` → `active`.

## 5. Verification

| Test | Result |
|---|---|
| `curl http://192.168.56.11/app/` | **200**, 1840 bytes |
| `curl http://127.0.0.1:8080/app/` (NAT forward → VM:80) | **200** |
| content markers | `Served from inside a container`, `labsite:1.0` |
| `curl -I http://192.168.56.11/app/` | `HTTP/1.1 200 OK`, `X-Lab-Proxy: nc-server/nginx` |
| `curl http://192.168.56.11/` | **200** (static site unaffected) |
| `curl http://192.168.56.11/proxy-health` | `proxy-ok` |
| `curl http://192.168.56.11/app` | **301** → `/app/`, followed → 200 |
| `curl http://192.168.56.11:8081/` | **000** — connection refused |
| `curl http://127.0.0.1:8081/` (old host forward) | **000** — dead, nothing listens |
| `ufw status` | only `22` (labnet) and `80` remain |

Bindings prove the isolation:

```
LISTEN 127.0.0.1:8081   docker-proxy      <- loopback only
LISTEN 0.0.0.0:80       nginx (3 pids)    <- public
```

Nginx access log shows the proxied requests and the real client:

```
192.168.56.1 - - [...] "GET /app/ HTTP/1.1" 200 1840 "-" "curl/8.5.0"
10.0.2.2     - - [...] "GET /app/ HTTP/1.1" 200 1840 "-" "curl/8.5.0"
```

Container log shows the same request arriving **from the proxy**, with the original client in the
forwarded header (last field = `X-Real-IP`):

```
172.17.0.1 - - [...] "GET / HTTP/1.1" 200 1840 "-" "curl/8.5.0" "192.168.56.1"
172.17.0.1 - - [...] "GET / HTTP/1.1" 200 1840 "-" "curl/8.5.0" "10.0.2.2"
```

## 6. Failure behaviour

```bash
docker stop labsite
curl http://192.168.56.11/app/     # 502
curl http://192.168.56.11/         # 200  (static site unaffected)
```

`/var/log/nginx/labsite.error.log`:

```
[error] connect() failed (111: Connection refused) while connecting to upstream,
client: 192.168.56.1, request: "GET /app/ HTTP/1.1", upstream: "http://127.0.0.1:8081/"
```

After `docker start labsite`, `/app/` returned **200** again within ~2 s. This is the useful
property of a proxy: one broken backend degrades one path, and the failure is recorded with the
exact upstream address.

## 7. Rollback

```bash
# proxy only
cp /root/labsite.a02.bak /etc/nginx/sites-available/labsite && nginx -t && systemctl reload nginx

# back to the A06 exposure model (not recommended)
docker rm -f labsite
docker run -d --name labsite -p 8081:80 labsite:1.0
ufw allow 8081/tcp

# or revert the VM
scripts/lab.sh snap-restore nc A08-pre
```

## 8. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | `GET /app` returned 404 | `location /app/` only matches with the trailing slash, so the bare path fell into `try_files` | added `location = /app { return 301 /app/; }` |
| 2 | Host forward `127.0.0.1:8081` now returns 000 | the VirtualBox forward still exists but the VM no longer listens on `192.168.56.11:8081`/NAT `:8081` | left in place (harmless); documented how to delete it (`ISSUES.md` #15) |
| 3 | `sudo -n` over plain `ssh` failed with "a password is required" | sudo needs the account password even with key-only SSH | used `scripts/lab.sh sudo`, which feeds it on stdin |

`ISSUES.md` #14/#15 record #1 and #2.

## 9. What I learned

A reverse proxy is mostly an act of *subtraction*: the interesting part was not adding `proxy_pass`
but taking the container off the network entirely, so that the proxy is the only door and the
firewall rule for 8081 could be deleted. That also resolves the A06 warning that Docker writes
iptables rules ahead of UFW — publishing to `127.0.0.1` makes the question moot, because there is
no external listener to bypass anything. Two details that matter in practice: the trailing slash on
`proxy_pass` is not cosmetic (it decides whether the backend sees `/app/x` or `/x`), and forwarding
`X-Real-IP` is what keeps access logs meaningful once every request arrives from `172.17.0.1` —
visible directly in the container's log lines above. Finally, testing the down state on purpose
turned an unknown into a known: 502 in ~0 s with the upstream named in the error log, while `/`
kept serving.
