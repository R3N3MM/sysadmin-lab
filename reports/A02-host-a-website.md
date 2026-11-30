# A02 — Host a website

**Phase:** A (Fundamentals) · **Difficulty:** Easy · **Date:** 2026-11-23
**Target:** `nc-server` (192.168.56.11) · **Status:** ✅ Done and verified · **Snapshot:** `A02-done`

---

## 1. Objective

Serve a static site from VM1 with Nginx: a dedicated document root, a proper server block,
a configuration test before reload, and proof that the host can fetch the page over the
private labnet address (with a NAT port-forward as a secondary path).

## 2. What was built

| Item | Value |
|---|---|
| Web server | nginx/1.24.0 (Ubuntu), installed from the distro repo |
| Document root | `/var/www/labsite` (owned `root:root`, file `644`) |
| Page | `index.html` — name, date (23 Nov 2026), "about this lab", inline CSS, no JS |
| Server block | `/etc/nginx/sites-available/labsite` → symlink in `sites-enabled/`, default site removed |
| Listen | `80` (IPv4+IPv6), `default_server` |
| Logs | `/var/log/nginx/labsite.access.log`, `labsite.error.log` |
| Host reachability | direct `http://192.168.56.11` + NAT forward `127.0.0.1:8090 → VM1:80` |

## 3. Commands used

```bash
# files prepared on the host and copied in (no heredocs over ssh, so content is reproducible)
scp configs/labsite-index.html labadmin@127.0.0.1:/tmp/labsite-index.html
scp configs/nginx-labsite.conf  labadmin@127.0.0.1:/tmp/labsite.conf

# privileged deployment (password on stdin, never in argv)
ssh ... "sudo -S bash -c '
  apt-get update -q && apt-get install -y nginx
  mkdir -p /var/www/labsite
  install -m 644 /tmp/labsite-index.html /var/www/labsite/index.html
  install -m 644 /tmp/labsite.conf /etc/nginx/sites-available/labsite
  ln -sfn /etc/nginx/sites-available/labsite /etc/nginx/sites-enabled/labsite
  rm -f /etc/nginx/sites-enabled/default
  nginx -t && systemctl enable --now nginx && systemctl reload nginx'"

# port-forward conflict fix
VBoxManage controlvm nc-server natpf1 delete "http"
VBoxManage controlvm nc-server natpf1 "http,tcp,127.0.0.1,8090,,80"

# verification
curl -sS -i http://192.168.56.11
curl -sS -i http://127.0.0.1:8090
```

Server block:

```nginx
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name 192.168.56.11 localhost _;
    root /var/www/labsite;
    index index.html;
    access_log /var/log/nginx/labsite.access.log;
    error_log  /var/log/nginx/labsite.error.log;
    location / { try_files $uri $uri/ =404; }
}
```

## 4. Verification output

```
$ nginx -t
nginx: the configuration file /etc/nginx/nginx.conf syntax is ok
nginx: configuration file /etc/nginx/nginx.conf test is successful

$ curl -i http://192.168.56.11
HTTP/1.1 200 OK
Server: nginx/1.24.0 (Ubuntu)
Content-Type: text/html
Content-Length: 2311

$ curl -s http://192.168.56.11 | grep -oE 'René Morales Martinez|23 November 2026|About this lab'
23 November 2026
About this lab
René Morales Martinez

$ curl -o /dev/null -w '%{http_code} %{size_download}' http://127.0.0.1:8090
200 2311

$ sudo tail -3 /var/log/nginx/labsite.access.log
192.168.56.1 - - [23/Nov/2026:07:45:29 +0000] "GET / HTTP/1.1" 200 2311 "-" "curl/8.5.0"
```

`systemctl is-active nginx` → `active`; `nginx -v` → `nginx version: nginx/1.24.0 (Ubuntu)`.

## 5. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | `curl http://127.0.0.1:8080` returned 13 bytes (`x-load-balancer: ubuntu-haproxy`, `backend=web2`) instead of the lab page | Host port 8080 was already bound by the user's `ubuntu-lb` Docker/haproxy stack; the VirtualBox NAT rule could not bind and traffic went to the container | Left the container alone; moved the VM's forward to `127.0.0.1:8090 → :80`. Direct `http://192.168.56.11` was never affected. |
| 2 | `8081` is already reserved for A06 | Same class of problem — a host service may already own it. | Will re-check before A06 and pick a free port if needed (no change now). |
| 3 | `Processing triggers for ufw` during install | Ubuntu ships ufw by default (inactive) | Noted; A07 configures and enables it deliberately. |

Recorded in `ISSUES.md` (#7).

## 6. What I learned

A working service and a working *route to* the service are two different things. Nginx was correct on
the first try (`nginx -t` passed, 200 with the right bytes over labnet), but the forwarded port lied:
the 13-byte response with an `x-load-balancer` header was a different server entirely — a Docker
container that already owned host port 8080. Ports are a shared, first-come resource, so the fix was to
stop assuming a number is free and verify who is listening (`ss -ltnp`) before binding. The reliable
pattern is: deploy → test locally inside the VM → test over the private network → test the forwarded
path, and only then trust it. Also, using `install -m 644` for deployment keeps ownership and
permissions explicit instead of depending on the umask of whatever shell did the copy.

## 7. Follow-up (same day): took over port 8080

At the user's request the 8080 conflict was removed instead of routed around:

- `ubuntu-lb` compose stack (`~/ubuntu-lb/compose.yaml`) — owned `127.0.0.1:8080` and `:8404`
- `ubuntu-server-vm` (QEMU-in-Docker leftover) — owned `127.0.0.1:8081/8082/2222/8405`

Both were **stopped, not deleted**. Restart policy is `unless-stopped`, so a reboot will not bring them
back; restore with `docker start ubuntu-lb ubuntu-lb-web1 ubuntu-lb-web2 ubuntu-server-vm` or
`docker compose -f ~/ubuntu-lb/compose.yaml up -d`.

NAT rule is now `127.0.0.1:8080 -> VM1:80`; `curl http://127.0.0.1:8080` returns
`200`, 2311 bytes, `Server: nginx/1.24.0 (Ubuntu)`. Freeing the QEMU container also raised available
host RAM from 4.0 to 4.6 GiB and dropped swap from 4.3 to 3.5 GiB. Port 8081 is now reserved for A06.
