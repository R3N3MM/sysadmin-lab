# A06 — Install Docker and run a website in a container

**Phase:** A (Fundamentals) · **Difficulty:** Medium · **Date:** 2026-11-24
**Target:** `nc-server` · **Status:** ✅ Done and verified · **Snapshot:** `A06-pre`, `A06-done`

---

## 1. Objective

Install Docker Engine from Docker's official apt repository (not the snap), give `labadmin` access
without sudo, prove the daemon works with `hello-world`, then build and run a custom Nginx image
(`labsite:1.0`) published on host port `8081`, verify it from the host, and clean it up.

## 2. Install (official repository)

```bash
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
  https://download.docker.com/linux/ubuntu noble stable" > /etc/apt/sources.list.d/docker.list
apt-get update && apt-get install -y docker-ce docker-ce-cli containerd.io \
  docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker
usermod -aG docker labadmin
```

| Item | Result |
|---|---|
| Docker Engine | `29.10.0` (build `fdd4b8e`) |
| Compose plugin | `v5.8.0` |
| Service | `docker.service` active + enabled at boot |
| Packages | 7 new, 94.1 MB download, 379 MB installed |
| `labadmin` groups | `... docker` (needs a **new** login session to take effect) |

Why the official repo and not snap: predictable upstream versions, the CLI/daemon pair stays in sync,
and `docker` behaves normally with systemd units and file paths — the snap's confinement complicates
volume paths and `docker` group semantics.

## 3. hello-world

```bash
docker run --rm hello-world
```
→ pulled `hello-world:latest` (25.9 kB) and printed `Hello from Docker!`. Run as `labadmin` with no
sudo, which proves the group membership works. The `--rm` flag removes the container on exit.

## 4. Custom image

`configs/docker-labsite/Dockerfile`:

```dockerfile
FROM nginx:alpine
LABEL org.opencontainers.image.title="labsite" ...
COPY index.html /usr/share/nginx/html/index.html
EXPOSE 80
```

Built in `~/docker-labsite` on the VM:

```bash
docker build -t labsite:1.0 .
docker run -d --name labsite -p 8081:80 labsite:1.0
```

The image bakes the HTML in at build time — no bind mount — so the container is self-contained and
`docker run` behaves identically anywhere the image exists.

## 5. Verification

| Check | Result |
|---|---|
| `docker ps` | `labsite` · `labsite:1.0` · `Up` · `0.0.0.0:8081->80/tcp` |
| `docker images` | `labsite:1.0` 102 MB, `hello-world:latest` 25.9 kB |
| `docker logs labsite` | nginx started, workers 29/30 spawned |
| `curl 127.0.0.1:8081` (host) | **200**, 1840 bytes |
| `curl 192.168.56.11:8081` (host, direct) | **200** |
| Page content | `René Morales Martinez`, `Served from inside a container`, `labsite:1.0` |
| after `docker rm` | `docker ps -a` empty for the lab, port 8081 closed (connection reset) |

Container port `80` is published on the VM's `8081`, and the existing VirtualBox NAT forward
`127.0.0.1:8081 → VM1:8081` carries it to the host. Two independent web servers now run on VM1:
the VM's Nginx on `:80` and the container on `:8081`.

## 6. Cleanup

```bash
docker stop labsite && docker rm labsite
```
The container (and its writable layer) is gone; the image `labsite:1.0` is kept so `docker run` can
recreate it in seconds. Verified with `docker ps -a` and a curl that now fails — a *closed* port is
the proof the cleanup was real.

## 7. Problems and things worth knowing

| # | Observation | Meaning |
|---|---|---|
| 1 | Group membership only applies to new sessions | `usermod -aG docker` does not change the current shell; a fresh SSH login was needed (`id -nG` shows `docker`) |
| 2 | Image is 102 MB, not ~20 MB | BuildKit adds attestation manifests; the nginx:alpine layers themselves are small |
| 3 | Docker publishes ports by inserting its own iptables rules **before** UFW | A container port can be reachable even with a restrictive UFW policy — A07/A09 must account for this instead of assuming UFW covers it |
| 4 | `docker` group ≈ root | Membership allows mounting the host filesystem into a container; treated as an admin-only group, not a convenience group |

No failures occurred; the only surprise was #1, which looked like "docker permission denied" until a new
session was opened.

## 8. What I learned

A container image is a build artifact, not a running service: baking the HTML into the image with
`COPY` made the result reproducible, while a bind mount would have tied it to one VM's disk. The
`-p 8081:80` mapping is really two hops here — Docker publishes on the VM's 8081, and VirtualBox
forwards the host's 8081 — which is why testing **from the host** matters; `curl` inside the VM would
have passed even with a broken forward. Two operational facts stuck: group changes only apply to new
logins (the `docker` group is effectively root, so it is a privilege, not a convenience), and Docker
writes its own firewall rules ahead of UFW, so "the firewall is on" does not automatically mean
"container ports are closed". Cleanup was verified by the port closing, not by trusting the command's
exit code.
