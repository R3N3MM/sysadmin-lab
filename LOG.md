# LOG — sysadmin-lab

Append-only command log. Every entry: what ran, and **why**.
Secrets are referenced as `$LABADMIN_PW` (stored in `secrets.env`, chmod 600, gitignored) and are never echoed.

---

## 2026-11-23 — Environment check (read-only, pre-approval)

```bash
cat /etc/os-release; whoami; ls -ld ~/Desktop ~/Desktop/projects
```
Why: confirm Pop!_OS 24.04, home layout, whether the project dir already exists.

```bash
command -v VBoxManage; VBoxManage --version
dpkg -l | grep -iE 'virtualbox|linux-headers'
```
Why: global rule 1 — verify VirtualBox is installed before any VM work. Found 7.2.22.

```bash
nproc; grep -m1 'model name' /proc/cpuinfo; grep -c -E 'vmx|svm' /proc/cpuinfo; ls -l /dev/kvm
free -h; df -hT /
```
Why: check CPU/virtualization support, RAM headroom (only 3.2 GiB available — flagged as risk), free disk (451 G).

```bash
VBoxManage list hostonlyifs; VBoxManage list vms; VBoxManage list runningvms
```
Why: see whether the `labnet` host-only network and any name-clashing VMs already exist.
Result: no host-only iface; one unrelated VM `Kali Linux` (left untouched).

```bash
for t in openssl curl wget genisoimage mkisofs ssh ssh-copy-id rsync nmap stress-ng; do command -v $t; done
```
Why: inventory tooling needed across the lab. Missing: genisoimage/mkisofs (not required), stress-ng (installed inside VM1 in A09), sshpass (installed on host for A01 automation, approved).

```bash
id; lsmod | grep '^vbox'; ip -brief addr; ip route show default
ss -ltnp | grep -E ':(22|80|443|2201|2202|3000|8080|8081|9090)\>'
docker ps --format '{{.Names}}\t{{.Image}}'
```
Why: confirm group membership (vboxusers), kernel modules, host IP (192.168.1.111), free ports for NAT forwards,
and identify RAM consumers (13 running containers, incl. a QEMU container) that explain the low free RAM.

```bash
curl -s https://releases.ubuntu.com/24.04/SHA256SUMS | grep live-server-amd64
curl -sI https://releases.ubuntu.com/24.04/ubuntu-24.04.3-live-server-amd64.iso
VBoxManage unattended install --help
timedatectl show -p Timezone --value
```
Why: confirm internet + get official ISO checksum list + confirm `--user-password-file=stdin` exists
(so the password never appears in argv or logs) + host timezone (Africa/Johannesburg) for the installer.

---

## 2026-11-23 — A01 — step 0: project scaffold

```bash
mkdir -p ~/Desktop/projects/sysadmin-lab/{reports,configs,scripts,artifacts,isos}
umask 077; echo "LABADMIN_PW=$(openssl rand -hex 24)" > secrets.env; chmod 600 secrets.env
git init
```
Why: create the deliverable tree, generate the lab admin password with openssl (never hardcoded/printed),
lock it to 600, and start a local git repo so `.gitignore` actually protects the secret.

## 2026-11-23 — A01 — step 1: host-only "labnet" network

```bash
VBoxManage hostonlyif create
```
Why: VMs need a private L2 segment the host can also reach (so `curl 192.168.56.11` works per A02).
Result: `vboxnet0` created at 192.168.56.1/24 with DHCP **disabled** (we use static netplan). No sudo needed (user in `vboxusers`).
Note: VirtualBox host-only devices cannot be renamed, so `vboxnet0` == "labnet" in all docs.

## 2026-11-23 — A01 — step 2: VM definitions

```bash
VBoxManage createvm --name nc-server --ostype Ubuntu24_LTS_64 --register
VBoxManage createmedium disk --filename "~/VirtualBox VMs/nc-server/nc-server.vdi" --size 40960 --variant Standard
VBoxManage storagectl nc-server --name SATA --add sata --controller IntelAhci
VBoxManage storageattach nc-server --storagectl SATA --port 0 --device 0 --type hdd --medium ...
VBoxManage modifyvm nc-server --cpus 2 --memory 4096 --vram 16 --graphicscontroller vmsvga \
  --firmware bios --ioapic on --pae on --nestedpaging on --rtcuseutc on \
  --nic1 nat --nictype1 82540EM --nic2 hostonly --hostonlyadapter2 vboxnet0 --nictype2 82540EM \
  --audio-enabled off --clipboard-mode disabled --boot1 dvd --boot2 disk \
  --natpf1 "ssh,tcp,127.0.0.1,2201,,22" --natpf1 "http,tcp,127.0.0.1,8080,,80" --natpf1 "app,tcp,127.0.0.1,8081,,8081"
# same for storage-server: 1 vCPU, 2048 MB, 20480 MB disk, ssh forward 2202
```
Why: build both machines to the sizes in the brief; dynamic VDI so ~60 GB is an upper bound, not allocated up front.
SSH forward bound to 127.0.0.1 on purpose — no SSH exposure on the LAN. NIC1 NAT = internet, NIC2 host-only = labnet.

```bash
VBoxManage showvminfo nc-server --machinereadable | grep -E 'cpus|memory|nic|Forwarding'
```
Why: verify 2 vCPU / 4096 MB / NAT+hostonly / 3 port forwards before installing.

## 2026-11-23 — A01 — step 5: unattended install (first attempt failed)

```bash
grep '^LABADMIN_PW=' ../secrets.env | cut -d= -f2- | VBoxManage unattended install nc-server \
  --iso=ubuntu-24.04.5-live-server-amd64.iso --user=labadmin --user-password-file=stdin \
  --full-user-name="Lab Admin" --locale=en_US --country=US --time-zone=Africa/Johannesburg \
  --hostname=nc-server --no-install-additions \
  --script-template=$HOME/Desktop/projects/sysadmin-lab/configs/ubuntu-autoinstall-user-data \
  --start-vm=headless
```
Why: install Ubuntu 24.04 headless with OpenSSH, password read from stdin (never argv/logs).
Result: **failed immediately** — `Incomplete hostname 'nc-server' - must include both a name and a domain`.
Fix: `--hostname=nc-server.lab` (FQDN required). VM was still poweroff, so nothing to repair.
Cause recorded in ISSUES.md #3.

```bash
sha256sum -c <(grep 'ubuntu-24.04.5-live-server-amd64.iso' SHA256SUMS)
```
Why: verify the 3.9 GB ISO against the official checksum before trusting it. Result: OK (97f3d7ff…0fd8).

## 2026-11-23 — A01 — step 5b: install retry + readiness probe

```bash
VBoxManage unattended install nc-server --hostname=nc-server.lab --user=labadmin \
  --user-password-file=stdin --full-user-name="Lab Admin" --locale=en_US --country=US \
  --time-zone=Africa/Johannesburg --no-install-additions \
  --script-template=$PWD/configs/ubuntu-autoinstall-user-data --start-vm=headless
```
Why: retry after the FQDN fix. Password read from `secrets.env` via stdin (`--user-password-file=stdin`), so it never
appears in argv, shell history, or this log. Verified progress by screenshot (`VBoxManage controlvm ... screenshotpng`)
because the VM is headless.

```bash
ssh-keygen -f .ssh/known_hosts -R '[127.0.0.1]:2201'
```
Why: the live installer's host key was cached; on the first real boot the changed key made ssh treat it as MITM and
silently disable password auth (`Permission denied`). Removing the stale entry fixed login.

```bash
ssh -p 2201 labadmin@127.0.0.1 hostname   # readiness probe: must print "nc-server"
```
Why: `nc -z` gave a false positive (live installer + NAT proxy accept the TCP handshake), so readiness is now
proven by an authenticated login instead.

## 2026-11-23 — A01 — step 6: labnet config + updates (VM1)

```bash
VBoxManage dhcpserver modify --ifname vboxnet0 --disable
```
Why: a DHCP server existed on labnet despite the interface showing "DHCP: Disabled"; it gave VM1 192.168.56.101.
We need deterministic static IPs, so the DHCP service was disabled.

```bash
scp configs/netplan-60-labnet-nc-server.yaml labadmin@127.0.0.1:/tmp/60-labnet.yaml
ssh ... "sudo -S bash -c 'install -m 600 -o root -g root /tmp/60-labnet.yaml /etc/netplan/60-labnet.yaml &&
  printf \"network: {config: disabled}\n\" > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg && netplan apply'"
```
Why: static 192.168.56.11/24 on enp0s8 (NAT adapter keeps DHCP for internet). cloud-init networking is disabled so it
cannot overwrite the static config on reboot. `sudo -S` reads the password from stdin (never argv).

```bash
ssh ... "sudo -S bash -c 'apt-get update -q && apt-get -y full-upgrade'"
```
Why: baseline patching per the brief. No reboot required afterwards (checked /var/run/reboot-required).

```bash
ssh ... 'curl -sS -o /dev/null -w "%{http_code}" https://ubuntu.com; ping -c2 8.8.8.8; ping -c2 192.168.56.1'
ping -c2 192.168.56.11   # from host
```
Why: A01 verification — internet via NAT, DNS, labnet gateway reachable, and host can reach VM1 on the private net.
Results: HTTP 200, 0% loss to 8.8.8.8 and to 192.168.56.1, 0% loss host->VM1.

## 2026-11-23 — A01 — step 6b: VM2 install + config

```bash
VBoxManage unattended install storage-server --hostname=storage-server.lab ... --start-vm=headless
ssh-keygen -f .ssh/known_hosts -R '[127.0.0.1]:2202'   # same stale-key issue as VM1
scp configs/netplan-60-labnet-storage-server.yaml labadmin@127.0.0.1:/tmp/60-labnet.yaml
ssh ... "sudo -S bash -c 'install ... /etc/netplan/60-labnet.yaml && disable cloud-init netcfg && netplan apply'"
ssh ... "sudo -S bash -c 'apt-get update -q && apt-get -y full-upgrade'"
```
Why: same build/config/patch pipeline as VM1, targeting 192.168.56.12 and NAT port 2202.

## 2026-11-23 — A01 — step 7: verification

```bash
ssh -p 2201 ... 'ping -c3 192.168.56.12'
ssh -p 2202 ... 'ping -c3 192.168.56.11; curl -o /dev/null -w %{http_code} https://ubuntu.com'
ping -c2 192.168.56.11; ping -c2 192.168.56.12   # from host
VBoxManage list runningvms
```
Why: prove both directions on labnet, VM2 internet, and host reachability — the A01 acceptance criteria.
Results: 0% loss in all directions, HTTP 200 from VM2, both VMs `running` headless.

## 2026-11-23 — A01 — step 8: snapshots

```bash
VBoxManage snapshot nc-server      take A01-done --description "Ubuntu 24.04.5, patched, 192.168.56.11/24, SSH 2201"
VBoxManage snapshot storage-server take A01-done --description "Ubuntu 24.04.5, patched, 192.168.56.12/24, SSH 2202"
```
Why: global rule 7 — a known-good rollback point after every completed task.

## 2026-11-23 — RAM fix (ISSUES #1)

```bash
docker stats --no-stream; ps -eo pid,rss,args --sort=-rss
flatpak kill com.rtosta.zapzap
pkill -f '/usr/lib/claude-desktop/claude-desktop'
```
Why: identify what actually holds RAM. Containers totalled ~1.3 GB; the desktop apps were the real load.
Closed only the two unused background apps (WhatsApp/ZapZap, Claude Desktop) at the user's request;
Discord and Steam stayed running. Result: available 3.2 -> 4.0 GiB, swap 5.8 -> 4.3 GiB.
Note: `pkill -f <pattern>` also matched my own shell command line and killed it — patterns must be
written so they cannot match the invoking command (e.g. `[c]laude-desktop`).

## 2026-11-23 — A02 — deploy static site

```bash
scp configs/labsite-index.html labadmin@127.0.0.1:/tmp/labsite-index.html
scp configs/nginx-labsite.conf  labadmin@127.0.0.1:/tmp/labsite.conf
ssh ... "sudo -S bash -c 'apt-get install -y nginx && mkdir -p /var/www/labsite &&
  install -m 644 /tmp/labsite-index.html /var/www/labsite/index.html &&
  install -m 644 /tmp/labsite.conf /etc/nginx/sites-available/labsite &&
  ln -sfn /etc/nginx/sites-available/labsite /etc/nginx/sites-enabled/labsite &&
  rm -f /etc/nginx/sites-enabled/default &&
  nginx -t && systemctl enable --now nginx && systemctl reload nginx'"
```
Why: install Nginx, deploy the page and server block declaratively from files kept in `configs/`,
validate the config before reloading, and make the service persistent across reboots.

```bash
VBoxManage controlvm nc-server natpf1 delete "http"
VBoxManage controlvm nc-server natpf1 "http,tcp,127.0.0.1,8090,,80"
curl -i http://192.168.56.11; curl -i http://127.0.0.1:8090
```
Why: host port 8080 was already owned by the user's Docker haproxy, so the forward silently pointed at
the wrong server. Moved it to 8090 (live change, no reboot). Both paths now return the 2311-byte page.

```bash
VBoxManage snapshot nc-server take A02-done --description "Nginx + /var/www/labsite, forward 8090"
```
Why: rule 7 — rollback point after a completed task.

## 2026-11-23 — port takeover (user request)

```bash
docker inspect ubuntu-lb --format '...'          # restart policy, compose dir
docker stop ubuntu-lb ubuntu-lb-web1 ubuntu-lb-web2 ubuntu-server-vm
VBoxManage controlvm nc-server natpf1 delete "http"
VBoxManage controlvm nc-server natpf1 "http,tcp,127.0.0.1,8080,,80"
curl -sS -i http://127.0.0.1:8080
```
Why: user asked to take over host port 8080 (and free the 808x range). `ubuntu-lb` (haproxy compose
project, ~/ubuntu-lb) owned 8080; `ubuntu-server-vm` (QEMU container) owned 8081/8082/2222/8405.
Containers were **stopped, not removed** — restart policy `unless-stopped` keeps them down across
reboots, and `docker start ...` or `docker compose -f ~/ubuntu-lb/compose.yaml up -d` restores them.
Result: :8080 now serves the lab page (200, 2311 bytes); 8081 free for A06; available RAM 4.0 -> 4.6 GiB,
swap 4.3 -> 3.5 GiB.

## 2026-11-23 — port 8080/8081: full removal

```bash
docker inspect ubuntu-lb ubuntu-lb-web1 ubuntu-lb-web2 ubuntu-server-vm > artifacts/pre-removal/<name>.json
docker rm ubuntu-lb ubuntu-lb-web1 ubuntu-lb-web2 ubuntu-server-vm
ss -ltnp | grep -E ':8080|:8081'
```
Why: user asked for the ports to be deleted, not just freed. Saved each container's full inspect JSON first so it
can be rebuilt, then removed the containers (images/volumes/compose file retained). Now the only 8080 listener is
VBoxHeadless (the lab forward) and 8081 is free for A06. Verified both `127.0.0.1:8080` and `192.168.56.11` return 200.

## 2026-11-24 — recovery after host reboot

```bash
VBoxManage list runningvms; VBoxManage showvminfo {nc-server,storage-server} --machinereadable | grep VMState
VBoxManage startvm nc-server --type headless
VBoxManage startvm storage-server --type headless
```
Why: both VMs were `aborted` after the host reboot. Restarted them headless; verified both static labnet IPs,
both SSH forwards and the website (200 on :8080 and 192.168.56.11) came back with no reconfiguration.
Gap noted: VMs are not registered for autostart (would need root to set the autostart DB path).

## 2026-11-24 — A03 — users, groups, permissions

```bash
scp scripts/03-setup-users-perms.sh labadmin@127.0.0.1:/tmp/03-setup.sh
ssh ... "sudo -S bash -c 'command -v setfacl || apt-get install -y acl; bash /tmp/03-setup.sh'"
```
Why: create the two groups and three users idempotently, then the three project directories with an explicit
ownership/mode contract: shared 2770 root:developers (setgid) + ACL g:readers:r-x, private 700 labadmin,
public 755 root. `acl` package needed for the readers r-x grant (chmod cannot express two groups).

```bash
scp scripts/03-test-perms.sh labadmin@127.0.0.1:/tmp/03-test.sh
ssh ... "sudo -S bash /tmp/03-test.sh"
```
Why: prove every permission rule by acting as the real user (`sudo -u alice|bob|carol`), including negative
tests. Result: 16/16 PASS.

```bash
VBoxManage snapshot nc-server take A03-done --description "A03: groups/users/perms"
```
Why: rollback point after the task.

## 2026-11-24 — tooling: scripts/lab.sh (maintained control plane)

```bash
scripts/lab.sh status | up | down | ssh <vm> | sudo <vm> | scp <vm> | ip <vm> | snap <vm>
scripts/vbox-lab-start.sh
```
Why: stop re-implementing VBox/SSH plumbing inline in every task (token cost + drift risk). One entry
point reads `secrets.env` at runtime, pins host keys in the project, and uses `sudo -S` on stdin.
`scripts/README.md` documents usage and a maintenance checklist.

## 2026-11-24 — fix: VMs must come back after a reboot

```bash
cp configs/vbox-lab.service ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable vbox-lab.service
loginctl enable-linger "$USER"          # Linger=yes -> unit runs at boot, no login needed
VBoxManage controlvm storage-server acpipowerbutton
systemctl --user start vbox-lab.service
systemctl --user restart vbox-lab.service
```
Why: after the host reboot both VMs were `aborted` and nothing restarted them. A user systemd unit
(starts both headless, ACPI shutdown on stop) plus linger makes the lab self-healing.
Verified: ACPI shutdown -> unit started VM2 with its static IP; full restart brought both back,
website 200 on :8080 and 192.168.56.11, `lab.sh ssh` and `lab.sh sudo` both work.

```bash
scripts/lab.sh up; scripts/lab.sh status; scripts/lab.sh ssh nc hostname; scripts/lab.sh sudo nc 'id -un'
```
Why: verify the toolkit end to end after the interrupted restart left both VMs poweroff.
Result: both running, site 200 on both paths, sudo path returns `root`.

## 2026-11-24 — A04 — network evidence collection

```bash
scripts/lab.sh snap nc A04-pre "before A04 DNS-break test"
scripts/lab.sh scp  nc artifacts/a04-collect-vm1.sh /tmp/a04.sh
scripts/lab.sh sudo nc 'bash /tmp/a04.sh' > artifacts/A04-vm1.txt
```
Why: one repeatable capture (addresses, routes, resolver, A/AAAA/MX for 3 domains, pings, tracepath,
ss, curl -I) so the report quotes real output instead of remembered output. Run as root so `ss -p`
can name processes. Host-side equivalents captured to `artifacts/A04-host.txt`.

## 2026-11-24 — A04 — deliberate DNS failure and restore

```bash
resolvectl dns enp0s3 192.0.2.1     # TEST-NET-1 black hole
resolvectl flush-caches
dig example.com; nslookup ubuntu.com; ping example.com; curl https://ubuntu.com   # symptoms
ping 1.1.1.1                                                                    # proves routing is fine
resolvectl revert enp0s3; resolvectl flush-caches                               # restore
```
Why: the brief requires one diagnosed broken setup. The break is transient (no file edited), so recovery
is guaranteed even if the session dies. Diagnosis: name resolution fails while raw-IP ICMP succeeds =>
DNS-only fault. Verified restore: dig answers again, curl 200, `resolvectl status` back to 10.0.2.3.

```bash
scripts/lab.sh snap nc A04-done "A04 complete: network tests done, DNS restored"
```
Why: rollback point after the task; also proves the DNS change left no residue.

## 2026-11-24 — A05 — SSH keys + hardening

```bash
scripts/lab.sh snap nc A05-pre ...; scripts/lab.sh snap storage A05-pre ...
ssh-keygen -t ed25519 -a 100 -f ~/.ssh/lab_ed25519 -N "" -C "sysadmin-lab-$(date +%F)"
ssh-copy-id -i ~/.ssh/lab_ed25519.pub -p 2201 labadmin@127.0.0.1   # and 2202
```
Why: dedicated per-lab key, private half stays on the host (600), public half installed on both VMs.
Tested key-only login BEFORE changing sshd, so hardening could not be the first time the key was used.

```bash
cat /etc/ssh/sshd_config.d/50-cloud-init.conf     # PasswordAuthentication yes
```
Why: check for the classic cloud-init drop-in. sshd keeps the FIRST value in lexical order, so the new
file had to sort before 50-*.

```bash
scp configs/sshd-00-lab-hardening.conf <vm>:/tmp/
scripts/lab.sh sudo <vm> 'install -m 600 -o root -g root /tmp/00-lab-hardening.conf /etc/ssh/sshd_config.d/ &&
  sshd -t && systemctl reload ssh && sshd -T | grep -E "passwordauth|permitroot|allowusers"'
```
Why: disable password auth, root login and kbd-interactive; restrict to labadmin. `sshd -t` validates before
reload; `sshd -T` proves the *effective* config. A ControlMaster session was held open during the reload
(`ssh -M -S /tmp/lab-<vm>.sock -fN`) as a rollback channel, then closed with `-O exit`.

```bash
ssh -o BatchMode=yes nc 'hostname; whoami'                 # key login OK
ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no nc true   # denied (publickey)
ssh -i ~/.ssh/lab_ed25519 root@127.0.0.1 -p 2201 true      # denied
```
Why: positive and negative verification — password/root refusal is the actual acceptance criterion.

```bash
scripts/lab.sh snap nc A05-done ...; scripts/lab.sh snap storage A05-done ...
```
Why: rollback points after the change; both VMs affected, so both snapshotted.

## 2026-11-24 — A06 — Docker Engine + containerised site

```bash
scripts/lab.sh snap nc A06-pre "before Docker install"
scripts/lab.sh scp nc scripts/06-install-docker.sh /tmp/06-docker.sh
scripts/lab.sh sudo nc 'bash /tmp/06-docker.sh'
```
Why: install from Docker's official apt repo (keyring + docker.list for noble) instead of the snap;
enable the service and add labadmin to the docker group. Result: Docker 29.10.0, Compose v5.8.0.

```bash
scripts/lab.sh ssh nc 'docker run --rm hello-world'
scripts/lab.sh ssh nc 'mkdir -p ~/docker-labsite'
scripts/lab.sh scp nc configs/docker-labsite/{Dockerfile,index.html} /home/labadmin/docker-labsite/
scripts/lab.sh ssh nc 'cd ~/docker-labsite && docker build -t labsite:1.0 .'
scripts/lab.sh ssh nc 'docker run -d --name labsite -p 8081:80 labsite:1.0'
```
Why: hello-world proves daemon + group access as a normal user; the image bakes the page in at build time
so it is self-contained. Port 8081 is published inside the VM and carried to the host by the existing
VBox NAT forward.

```bash
curl -o /dev/null -w '%{http_code} %{size_download}' http://127.0.0.1:8081    # 200 1840
curl -o /dev/null -w '%{http_code}' http://192.168.56.11:8081                 # 200
scripts/lab.sh ssh nc 'docker stop labsite && docker rm labsite'
```
Why: verify from the host (not just inside the VM) and then clean up; the port going dead is the proof.

```bash
scripts/lab.sh snap nc A06-done "Docker 29.10, labsite:1.0 built, container removed"
```

## 2026-11-24 — A07 — UFW firewall on nc-server

```bash
scripts/lab.sh snap nc A07-pre "before enabling UFW"
ssh -M -S /tmp/lab-nc-net.sock -fN -i ~/.ssh/lab_ed25519 labadmin@192.168.56.11 'true'
scripts/lab.sh sudo nc '
  ufw default deny incoming
  ufw default allow outgoing
  ufw allow from 192.168.56.0/24 to any port 22 proto tcp comment "SSH from labnet only"
  ufw allow 80/tcp comment "lab site"
  ufw allow 8081/tcp comment "containerised site"
  ufw logging low
  ufw --force enable'
```
Why: default-deny incoming with only the three services the lab needs. A ControlMaster session over
labnet was opened BEFORE enabling UFW as the rollback channel, because the rule set restricts SSH.

```bash
curl 192.168.56.11:80 / :8081 / 127.0.0.1:8080     # 200 200 200 (allowed)
nc -z 192.168.56.11 3306                            # blocked
ssh -p 2201 labadmin@127.0.0.1                      # timed out (NAT SSH blocked)
grep 'DPT=3306' /var/log/ufw.log                    # [UFW BLOCK] SRC=192.168.56.1
grep 'DPT=22 '  /var/log/ufw.log                    # [UFW BLOCK] SRC=10.0.2.2 IN=enp0s3
```
Why: verify allowed and blocked paths from the host, and read the kernel log for the real source
addresses. Key discovery: NAT-forwarded SSH arrives from 10.0.2.2, so "22 from labnet only" blocks it.

```bash
# tooling follow-up: admin moves to labnet
# scripts/lab.sh: NET_MODE / LAB_NET, vm_host(), vm_port()
# ~/.ssh/config:  nc, storage -> 192.168.56.11/.12:22 ; nc-nat, storage-nat kept for reference
scripts/lab.sh ssh nc 'hostname'; scripts/lab.sh sudo nc 'id -un'; scripts/lab.sh ssh storage 'hostname'
LAB_NET=0 scripts/lab.sh ssh nc 'hostname'     # fails by design
```
Why: keep the control plane working after the firewall change; labnet is the supported path.

```bash
# cleanup + snapshot
kill <pid of temp 3306 listener>   # 8081 http.server was already gone
ssh -S /tmp/lab-nc-net.sock -O exit labadmin@192.168.56.11
scripts/lab.sh snap nc A07-done "A07: UFW active, deny incoming, SSH labnet-only, 80/8081 allowed"
```
Why: temporary test listeners must not outlive the task; the snapshot is the rollback point for later
tasks (e.g. fail2ban in A08/B-tasks).

## 2026-11-26 — A08 — nginx reverse proxy for the container

```bash
scripts/lab.sh snap nc A08-pre "before reverse proxy"
scripts/lab.sh ssh nc 'docker run -d --name labsite --restart unless-stopped -p 127.0.0.1:8081:80 labsite:1.0'
scripts/lab.sh scp nc configs/nginx-labsite.conf /tmp/nginx-labsite.conf
scripts/lab.sh sudo nc 'cp -a /etc/nginx/sites-available/labsite /root/labsite.a02.bak &&
  install -m 644 -o root -g root /tmp/nginx-labsite.conf /etc/nginx/sites-available/labsite && nginx -t'
scripts/lab.sh sudo nc 'systemctl reload nginx && systemctl is-active nginx'
```
Why: one public port, one front door. The container is published on 127.0.0.1 only, so it is
unreachable from the network; /app/ is proxied with Host/X-Real-IP/X-Forwarded-For/X-Forwarded-Proto.
A02 config kept at /root/labsite.a02.bak for rollback; nginx -t validated before reload.

```bash
scripts/lab.sh sudo nc 'ufw delete allow 8081/tcp'
```
Why: the direct container port no longer exists (loopback publish), so the UFW rule was dead weight.
This also removes the A06 concern that Docker inserts rules ahead of UFW.

```bash
curl 192.168.56.11/app/      # 200 1840
curl 127.0.0.1:8080/app/     # 200 (NAT -> VM:80)
curl -I 192.168.56.11/app/   # X-Lab-Proxy: nc-server/nginx
curl 192.168.56.11/app       # 301 -> /app/
curl 192.168.56.11:8081/     # 000 (refused)
curl 127.0.0.1:8081/         # 000 (old host forward is dead)
curl 192.168.56.11/proxy-health   # proxy-ok
```
Why: verify the allowed path, the redirect, and that no direct path to the container survives.

```bash
scripts/lab.sh ssh nc 'docker stop labsite'   # /app/ -> 502, / -> 200, error log names upstream
scripts/lab.sh ssh nc 'docker start labsite'  # /app/ -> 200 again
```
Why: prove graceful degradation — a dead backend must fail one path, quickly and visibly.

```bash
scripts/lab.sh snap nc A08-done "A08: nginx reverse proxy /app/ -> container on 127.0.0.1:8081"
```

## 2026-11-26 — A09 — resource monitoring under controlled load

```bash
scripts/lab.sh snap nc A09-pre "before monitoring tools and stress tests"
scripts/lab.sh sudo nc 'apt-get install -y -q stress-ng iotop'
scripts/lab.sh sudo nc 'sed -i "s/^ENABLED=\"false\"/ENABLED=\"true\"/" /etc/default/sysstat && systemctl restart sysstat'
```
Why: htop and sysstat were already present but sysstat collection was disabled, so sar had no history.
Enabled the 10-minute collector; installed stress-ng (load generator) and iotop.

```bash
scripts/lab.sh scp nc scripts/09-monitor.sh /tmp/09-monitor.sh
scripts/lab.sh sudo nc 'bash /tmp/09-monitor.sh' > artifacts/A09-monitor.txt
```
Why: one repeatable script samples baseline, then CPU (2 workers/45s), memory (1G/30s) and disk
(2x256M/30s) with mpstat/vmstat/iostat/free running alongside. Results: CPU 94% usr per core and
loadavg 2.00; mem used 488->1632 MiB with si/so 0 (no swap at all); disk 96-99% util, w_await 31-67 ms.

```bash
scripts/lab.sh ssh nc 'stress-ng --cpu 2 --timeout 20s & ... curl / and /app/ x5'
```
Why: pressure on the VM is not the same as pressure on the service. All 10 requests returned 200,
static 0.3-16 ms, proxied 3-16 ms.

```bash
scripts/lab.sh snap nc A09-done "A09: monitoring tools installed, CPU/mem/disk stress measured, sysstat collecting"
```
Why: rollback point; also captures the sysstat ENABLED change and the installed packages.

## 2026-11-27 — A09 follow-up — add swap to VM1 (fixes ISSUES #16)

```bash
scripts/lab.sh snap nc A09-swap-pre "before adding swapfile"
scripts/lab.sh sudo nc 'dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none &&
  chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  echo "/swapfile none swap sw 0 0" >> /etc/fstab
  echo "vm.swappiness=10" > /etc/sysctl.d/99-lab-swap.conf && sysctl -p /etc/sysctl.d/99-lab-swap.conf'
scripts/lab.sh sudo nc 'swapoff /swapfile && swapon -a && swapon --show && free -h'
```
Why: without swap the only failure mode above 3.8 GiB is the OOM killer. 2 GiB swapfile with
swappiness 10 gives a slow-down buffer instead. The swapoff/swapon -a cycle proves the fstab entry
works, not just the live session. No forced-pressure test: host had 3.2 GiB available, so a >3 GiB
in-VM allocation would have pushed the host into swap (would risk Discord/Steam).

```bash
scripts/lab.sh snap nc A09-swap-done "2GiB swapfile active, fstab entry, swappiness 10"
```

## 2026-11-27 — A10 — automated backups with verified restore

```bash
scripts/lab.sh snap nc A10-pre "before backup automation"
scripts/lab.sh scp nc configs/lab-backup.sh /tmp/lab-backup.sh
scripts/lab.sh scp nc configs/lab-backup.{service,timer} /tmp/    # (one scp each)
scripts/lab.sh sudo nc 'install -m 755 -o root -g root /tmp/lab-backup.sh /usr/local/sbin/lab-backup.sh
  install -m 644 /tmp/lab-backup.service /tmp/lab-backup.timer /etc/systemd/system/
  systemctl daemon-reload && systemctl enable --now lab-backup.timer && systemctl start lab-backup.service'
```
Why: tar of the five non-reproducible paths (site, nginx, sshd drop-ins, ufw rules, docker build
context), relative to / so restore needs no -P. Archive is 600 root-only, with a sha256 sidecar and a
`tar -tzf` read check before publication. Timer: daily 02:30, Persistent=true, 5 min jitter.

```bash
# restore proof
A=$(ls -1t /var/backups/lab/lab-*.tar.gz | head -1); mkdir -p /tmp/restore-test
tar -xzf "$A" -C /tmp/restore-test
diff -r /tmp/restore-test/var/www/labsite /var/www/labsite   # identical
cmp .../etc/nginx/sites-available/labsite /etc/nginx/...     # identical
diff -r .../sshd_config.d /etc/ssh/sshd_config.d             # identical
cmp .../etc/ufw/user.rules /etc/ufw/user.rules               # identical
```
Why: exit code 0 is not evidence; byte comparison against a scratch root is.

```bash
KEEP=2 /usr/local/sbin/lab-backup.sh   # x2 → prune logged, old sidecar removed
/usr/local/sbin/lab-backup.sh          # normal 7-day policy
scripts/10-pull-backup.sh nc           # host copy + sha256 checked on both ends
```
Why: prove rotation actually deletes, and prove the copy that leaves the VM is intact. The two quick
runs exposed a same-second filename collision (fixed with -1/-2 suffixes, ISSUES #17).

```bash
scripts/lab.sh snap nc A10-done "A10: automated backups (systemd timer), restore verified, host pull"
scripts/lab.sh snap nc PHASE-A-COMPLETE "Phase A complete: A01-A10 verified"
scripts/lab.sh snap storage PHASE-A-COMPLETE "Phase A complete: A01-A10 (storage untouched since A05)"
```

## 2026-11-27 — B01 — Nextcloud personal cloud

```bash
scripts/lab.sh snap nc B01-pre "before Nextcloud stack"
# secrets: openssl rand -base64 24 -> secrets.env (NEXTCLOUD_DB_ROOT_PW/DB_PW/ADMIN_PW/USER_PW)
scripts/lab.sh scp nc configs/nextcloud/compose.yaml /home/labadmin/nextcloud/compose.yaml
scripts/lab.sh scp nc /tmp/nc.env /home/labadmin/nextcloud/.env   # then rm local, chmod 600
scripts/lab.sh ssh nc 'cd ~/nextcloud && docker compose up -d'
```
Why: app+MariaDB+Redis with health-gated startup; app published on 192.168.56.11:8082 only, so the
service exists only on the lab subnet (Docker bypasses UFW, so bind address is the real control).
Approved download ~606 MB compressed.

```bash
curl -s http://192.168.56.11:8082/status.php          # installed:true, 35.0.3
curl -u labadmin -T probe.txt .../files/labadmin/probe.txt   # 201
curl -u labadmin .../probe.txt | cmp - probe.txt      # identical
curl -u labuser .../files/labadmin/private.txt        # 404 (isolation)
scripts/lab.sh ssh storage 'curl http://192.168.56.11:8082/status.php'   # from VM2
```
Why: prove DB-backed install, upload/download integrity, permission isolation, and labnet reachability
from the second VM — not just "the page loads".

```bash
occ maintenance:mode --on
mariadb-dump --single-transaction ... | gzip > /var/backups/lab/nextcloud-db-$TS.sql.gz
docker run --rm --entrypoint tar -v nextcloud_nc_data:/data:ro -v /var/backups/lab:/backup \
  nextcloud:apache czf /backup/nextcloud-data-$TS.tar.gz -C /data config data custom_apps themes
occ maintenance:mode --off
```
Why: consistent DB+data pair. `mysqldump` does not exist in mariadb:11 (use `mariadb-dump`, ISSUES #18);
the whole-volume archive was 327 MB, limiting to config/data/custom_apps/themes gives 61 MB (ISSUES #19).

```bash
scripts/lab.sh snap nc B01-done "B1: Nextcloud 35.0.3, labnet-only :8082, WebDAV + isolation verified, backup"
```

## 2026-11-27 — B02 — NFSv4 shared storage (VM2 -> VM1)

```bash
scripts/lab.sh snap nc B02-pre ...; scripts/lab.sh snap storage B02-pre ...
# both VMs: groupadd -g 2001 labshare; usermod -aG labshare labadmin
scripts/lab.sh sudo storage 'apt-get install -y nfs-kernel-server
  mkdir -p /etc/exports.d /srv/labshare; chown root:labshare /srv/labshare; chmod 2770 /srv/labshare
  echo "/srv/labshare 192.168.56.11(rw,sync,no_subtree_check,root_squash)" > /etc/exports.d/labshare.exports
  exportfs -ra; systemctl enable --now nfs-server'
```
Why: NFSv4 for Linux-to-Linux; fixed gid 2001 so numeric ownership survives; setgid dir so new files
inherit the group; root_squash so client root cannot create root files on the server.

```bash
scripts/lab.sh sudo storage 'ufw default deny incoming; ufw default allow outgoing
  ufw allow from 192.168.56.0/24 to any port 22 proto tcp
  ufw allow from 192.168.56.11 to any port 2049 proto tcp; ufw --force enable'
```
Why: NFS listens on 0.0.0.0:2049; restrict to the single client IP. NFSv4 needs no rpcbind/111, so
that port stays closed. ControlMaster over labnet held open during enable.

```bash
scripts/lab.sh sudo nc 'apt-get install -y nfs-common; mkdir -p /mnt/labshare
  mount -t nfs4 -o vers=4.2 192.168.56.12:/srv/labshare /mnt/labshare
  echo "192.168.56.12:/srv/labshare /mnt/labshare nfs4 defaults,_netdev,noatime,vers=4.2 0 0" >> /etc/fstab'
```
Why: explicit v4.2, `_netdev` so the mount waits for networking at boot.

```bash
# positive: labadmin writes; server sees 1000:2001
# negative: sudo -u alice write/read -> Permission denied
scripts/lab.sh sudo nc 'systemctl reboot'      # mount returns in ~15 s
scripts/lab.sh sudo storage 'systemctl restart nfs-server'   # export persists, client still reads
```
Why: ownership/permissions plus reboot and server-restart behaviour are the actual acceptance tests.

```bash
scripts/lab.sh snap nc B02-done ...; scripts/lab.sh snap storage B02-done ...
```

## 2026-11-27 — maintenance pass — close warnings from A1 to B2

```bash
scripts/lab.sh snap nc B02-fix-pre ...; scripts/lab.sh snap storage B02-fix-pre ...
VBoxManage controlvm nc-server natpf1 delete app        # dead 8081 forward
scripts/lab.sh sudo storage 'dd ... /swapfile 1GiB; mkswap; swapon; fstab; swappiness=10'
scripts/lab.sh sudo nc 'apt-get install -y traceroute'
```
Why: #15 dead forward removed (8080 still 200); VM2 had the same no-swap risk as VM1 (#21);
traceroute closes the A04 gap (#22).

```bash
# VM1 -> VM2 key for the A10 "SSH between VMs" requirement
scripts/lab.sh ssh nc 'ssh-keygen -t ed25519 -f ~/.ssh/lab_vm2_ed25519 -N ""'
scripts/lab.sh sudo storage 'cat /tmp/vm1-vm2.pub >> /home/labadmin/.ssh/authorized_keys'
scripts/lab.sh ssh nc 'ssh -o BatchMode=yes storage "hostname"'   # storage-server
```
Why: the brief's A10 requires VM-to-VM SSH; only host->VM had been tested (#23).

```bash
scripts/10-pull-backup.sh nc     # now prunes host copies beyond 3
```
Why: host copies had no retention. Tested with 3 seeded old archives: one pruned, 3 kept.

```bash
scripts/lab.sh snap nc B02-fix-done ...; scripts/lab.sh snap storage B02-fix-done ...
```

## 2026-11-27 — B03 — automated backups + tested restoration

```bash
scripts/lab.sh snap nc B03-pre ...; scripts/lab.sh snap storage B03-pre ...
# extended configs/lab-backup.sh: system config + Nextcloud DB dump + volume subset, one archive
# new configs/lab-backup-storage.sh: /srv/labshare + exports + ufw + fstab
scripts/lab.sh scp nc configs/lab-backup.sh /tmp/lab-backup.sh
scripts/lab.sh sudo nc 'install -m 0755 /tmp/lab-backup.sh /usr/local/sbin/lab-backup.sh'
scripts/lab.sh sudo nc 'systemctl start lab-backup.service'      # 12 s, 121 MB, 139 tables, 165 files
scripts/lab.sh sudo storage 'systemctl start lab-backup.service' # <1 s, share + config
```
Why: one archive per run, containing only non-reproducible data. Nextcloud DB + volume are read
under maintenance mode so they describe the same moment; an EXIT trap always turns it off; a missing
app container exits 3 instead of writing a Nextcloud-less archive.

```bash
scripts/10-pull-backup.sh                 # host keeps 3 newest per VM, verifies sha256
# nightly host cron at 03:15 runs the same script
```
Why: the on-VM archive is not off-box. The host copy is the disaster copy; it was tested by
restoring it on the other VM.

```bash
scripts/lab.sh sudo nc '/usr/local/sbin/03-restore-test.sh /var/backups/lab/lab-*.tar.gz'
```
Why: extracts to /var/tmp/restore-test, loads the dump into scratch DB `nextcloud_restore`, diffs
the volume against live. Found that the archived `config.php` said maintenance=true (ISSUES #25) —
fixed by refreshing config.php after maintenance mode is disabled.

```bash
# cross-VM: host copy -> storage-server -> extract -> sha256 + metadata manifests
diff -q /tmp/vm1-sha.txt /tmp/vm2-sha.txt     # identical, 176 files
```
Why: proves the off-box copy restores identically on a separate machine, not just on the source.

```bash
scripts/lab.sh snap nc B03-done ...; scripts/lab.sh snap storage B03-done ...
```
Note for B11: Fail2Ban's UFW/Nginx jails can ban the admin (seen in practice). Plan `ignoreip`
for loopback + 192.168.56.0/24, tuned thresholds, console/other-VM recovery, and verification.

## 2026-11-27 — B03 warning cleanup

```bash
scripts/lab.sh snap nc B03-fix-pre ...; scripts/lab.sh snap storage B03-fix-pre ...
# storage backup: rsync staging, repeat until 0 changes, then tar the static tree
scripts/lab.sh sudo storage 'systemctl start lab-backup.service'
# -> rsync pass 1: 3 changes, pass 2: 0 -> archive 10 entries; restore diff -r matches
```
Why: tarring the live NFS export could capture a torn file. Unexport was rejected by this exportfs
build and stopping nfs-server would hang the client; staging is non-disruptive and provably stable.

```bash
# pull script: remote sha256 first, skip 121 MB when unchanged; cron hourly
( crontab -l | grep -v 10-pull-backup.sh; echo '15 * * * * ... ./scripts/10-pull-backup.sh ...' ) | crontab -
./scripts/10-pull-backup.sh   # first: pull; second: "up to date" (3.6 s)
```
Why: a host that was off at 03:15 now catches up within an hour, and unchanged runs are cheap.

```bash
CLEANUP=1 /usr/local/sbin/03-restore-test.sh <archive>
```
Why: drop the scratch DB + dirs on success; keep them on failure for diagnosis. Earlier leftovers
(VM1 scratch DB/dirs, VM2 /var/tmp restore tree) were removed.

```bash
scripts/lab.sh snap nc B03-fix-done ...; scripts/lab.sh snap storage B03-fix-done ...
```

## 2026-11-30 — VirtualBox rename

```bash
VBoxManage controlvm nc-server savestate; VBoxManage controlvm storage-server savestate
VBoxManage modifyvm nc-server --name "NC Server"
VBoxManage modifyvm storage-server --name "Storage Server"
VBoxManage startvm "Storage Server" --type headless
VBoxManage startvm "NC Server" --type headless
```
Why: display names only; Linux guest hostnames stay `nc-server`/`storage-server` (hostnames cannot
contain spaces). VirtualBox renamed the machine folders and `.vbox` files, but disk UUIDs, snapshots
(`B03-fix-done`) and data are unchanged. `scripts/lab.sh` now maps aliases `nc`/`storage` (and the old
names) to the new VM names; `scripts/vbox-lab-start.sh`, `configs/vbox-lab.service` and the installed
user unit were updated to match. Services verified after resume.

## 2026-11-30 — B04 disk encryption (LUKS2)

```bash
scripts/lab.sh snap nc B04-pre "..."; scripts/lab.sh snap storage B04-pre "..."
scripts/lab.sh sudo storage 'systemctl start lab-backup.service'; scripts/10-pull-backup.sh storage
# attach a dedicated 2 GiB VDI (requires a full power-off, not saved state)
VBoxManage controlvm "Storage Server" acpipowerbutton
VBoxManage storageattach "Storage Server" --storagectl SATA --port 1 --device 0 --type hdd \
  --medium "$HOME/VirtualBox VMs/Ubuntu Server/Storage Server/encrypted-disk.vdi"
# guest: /dev/sdb, 2 GiB, serial VBfae7565d-794189bd
cryptsetup luksFormat --type luks2 --cipher aes-xts-plain64 --key-size 512 --pbkdf argon2id /dev/sdb
cryptsetup luksAddKey /dev/sdb <recovery-key>; cryptsetup open /dev/sdb labcrypt
mkfs.ext4 -L labsecure /dev/mapper/labcrypt; mount /dev/mapper/labcrypt /mnt/secure
```
Why: the brief requires a snapshot + separate backup first, a documented method, keys stored
separately, and a controlled-restart test. A dedicated disk keeps the OS/NFS data out of the
experiment. LUKS2 + AES-XTS-512 + Argon2id is the current standard; manual unlock is deliberate
because the VM is headless.

Keys (never on the VM, never committed): `secrets.env` (`LUKS_PASSPHRASE`, 600), 64-byte
`secrets/luks-recovery.key`, 16 MiB `secrets/luks-header.img` (sha256 `c978a2bc…`), and the private
`secrets/RECOVERY-README.md`. All are gitignored; `git check-ignore` confirms.

```bash
# controlled reboot test
systemctl reboot
cryptsetup status labcrypt            # inactive
mount /dev/sdb /mnt/secure            # rejected: crypto_LUKS
cryptsetup open --key-file wrong.key  # rejected
cryptsetup open --key-file recovery.key /dev/sdb labcrypt   # success, hash matches
cryptsetup open --key-file passphrase  /dev/sdb labcrypt     # success, hash matches
```
Verified: marker count on the raw device = 0; `secret.txt` sha256
`8a86a0d6c12e28dc3096cfe904e75299222c40a9d9be29188c5d92dc08c4331e`; keys removed; NFS/Nextcloud
healthy after reboot.

```bash
scripts/04-secure-disk.sh status|unlock|unlock-recovery|lock
```
Why: one safe entry point. It finds the disk by LUKS type + exact size (never `/dev/sdb`), stages a
key only for `cryptsetup open`, shreds it via a remote `trap`, and gives the mount root to the
owner of `secret.txt` so `labadmin` can read the protected file while other users cannot.

Snapshots: `B04-done` on both VMs (cold), then `B04-fix-done` on Storage after the mount-ownership
fix. Reports: `reports/B04-disk-encryption.md`, `reports/B04-WARNINGS.md`; issues #31–#42.

## 2026-11-30 — public repository

Published the project to **https://github.com/R3N3MM/sysadmin-lab** (public, default branch `master`).

```bash
git add -A && git commit -m "Build sysadmin lab: ..."
gh repo create R3N3MM/sysadmin-lab --public --source=. --remote=origin --push
```

Safety checks before the push: `git check-ignore` confirmed `secrets.env`, `secrets/`, `.ssh/`,
`backups/`, `isos/` and `artifacts/` are excluded; a byte scan for the passphrase, the recovery key
and private-key headers found only `secrets.env` (ignored); the remote tree was listed after the
push and contains none of those paths. The repo-local git identity is
`R3N3MM <R3N3MM@users.noreply.github.com>` so the public commits do not expose a personal email.

## 2026-12-01 — B05 monitoring dashboard (Grafana + Prometheus)

Monitoring is now a data path, not a screenshot: `node_exporter` on both VMs feeds Prometheus,
`blackbox_exporter` probes the HTTP/TCP services, and Grafana renders a provisioned 9-panel
dashboard. Everything runs on **NC Server** and is reachable only through Nginx at `/grafana/`.

```text
node        -> 127.0.0.1:9100 (nc)          and 192.168.56.12:9100 (storage, UFW from .11)
blackbox    -> 127.0.0.1:9115               probes /, /app/, /proxy-health, /status.php,
                                            ssh:22 on both VMs, nfs:2049
prometheus  -> 127.0.0.1:9090               15 s scrape, 15 d retention
grafana     -> 127.0.0.1:3000               published at http://192.168.56.11/grafana/
```

Deployed with `docker compose up -d` from `~/monitoring`, images pinned by digest
(Grafana OSS 13.0.2, Prometheus 3.16.0, blackbox_exporter 0.29.1). The datasource
(`uid: prometheus`) and the dashboard (`uid: lab-overview`, 9 panels) are provisioned from the
repo; `create-viewer.sh` creates the read-only `labviewer` account idempotently.

Verification: 10/10 targets `up`; Grafana `13.0.2` database `ok`; viewer gets `200` on the
dashboard and is denied admin routes; from Storage Server the site answers through Nginx while
direct `3000`/`9090`/`9100` are blocked; a Docker restart brought all three containers back.
Safe load: `stress-ng --cpu 2` pinned CPU at **100 %** (back to 3–4 %), and
`stress-ng --vm 1 --vm-bytes 1G --vm-keep` moved memory to **49 %** (`MemAvailable` min
1981 MiB). The 48 h history still shows load 1.76, CPU 83 %, the same memory minimum.

Access is four independent controls: UFW opens no dashboard port, Nginx allows only loopback +
`192.168.56.0/24` + the VirtualBox NAT range, Grafana requires a login, and the viewer role is
read-only.

**B05 warnings pass.** Pinned the images by digest; replaced the viewer-account manual steps with
`configs/monitoring/create-viewer.sh` after finding that Grafana 13 rejects form-encoded logins and
that `GET /api/admin/users` is unavailable on this build; documented the JSON login and the
absolute-remote-path `scp` rule.

**Unrelated fix found by the sweep:** `lab-backup.service` had failed once at 05:26 UTC during the
`config/config.php` refresh, right after the clock jumped a day and Docker restarted. The script now
retries the DB dump, volume read and config refresh up to 3 times (5 s apart), clearing each
extraction target first; two full runs succeeded afterwards (121 MB, 218 files) and both VMs report
0 failed units.

```bash
scripts/04-secure-disk.sh status        # unchanged: labcrypt locked
./scripts/lab.sh ssh nc 'docker compose -f /home/labadmin/monitoring/compose.yaml ps'
curl -s http://127.0.0.1:8080/grafana/api/health
```

Snapshots: `B05-pre` → `B05-done` on both VMs. Reports: `reports/B05-grafana.md`,
`reports/B05-WARNINGS.md`; issues #43–#55.

## 2026-12-01 — B06 storage capacity report

`scripts/06-storage-report.sh` reports capacity, used, available and use % for real filesystems
(local disk **and** the NFS mount from Storage Server), plus inode usage. It is read-only, has
monitoring-friendly exit codes, and is installed as `/usr/local/sbin/lab-storage-report` on NC.

```text
thresholds (worst signal wins): used % warn 80 / crit 90
                                free   warn < 5 GiB / crit < 1 GiB (only on volumes >= 20 GiB)
                                inodes warn 85 % / crit 95 %
exit codes: 0 OK, 1 warning, 2 critical, 3 could not collect
```

The free-space floor has a size guard because the host smoke test flagged a 65 %-used 1 GiB
`/boot/efi` as critical; below 4× the floor (20 GiB at defaults) the percentage rules govern.
Thresholds are printed in every report and validated before use (`--warn 500` → exit 3).

```bash
lab-storage-report
lab-storage-report --quiet        # cron: only problems + summary
lab-storage-report --json | jq    # byte counts, ready for an alert rule
```

Tested with `scripts/06-threshold-test.sh`, which builds a disposable **512 MiB loopback ext4** and
drives it to known fill levels — empty, 75 %, 92 %, 40 MiB free, 12 MiB free — asserting status
**and** exit code (8/8 checks pass). Live: NC `/` 33 % used, `/mnt/labshare` 22 %, inodes 9 %/8 %,
exit 0; Storage `/` 22 %, exit 0. Also verified `--du`, `--quiet`, JSON, inode overrides (WARN/CRIT)
and that the script contains no `rm`, `unlink`, `shred`, `truncate` or `find -delete`.

Two parsing defects found and fixed: tab delimiters collapsed empty fields (vfat rows dropped), and
the floor false-positive above. Snapshots: `B06-pre` → `B06-done` on both VMs.
Report: `reports/B06-storage-report.md`; issues #56–#58.

## 2026-12-01 — B06 warnings pass

Reviewed B06 against the failure it exists to catch and found one serious design flaw: the report
used a single bulk `df`, so one stale NFS mount timed out the command and the script exited 3 with
**no filesystem data** — the local disks disappeared exactly when visibility mattered. Collection
now enumerates mounts with `findmnt` (reads `/proc/self/mountinfo`, never `statfs`) and runs a
separate `timeout 10 df` per mount. An unreadable mount is listed under **`COULD NOT READ`**, every
other filesystem still reports, and the run exits 3 (incomplete) instead of pretending health.

Three smaller fixes:

```text
- inode query: `df -i --output=...` is rejected by coreutils; use --output alone
- free floors: --min-free-warn must be >= --min-free-crit (was accepted inverted)
- reasons: each row now says why it fired (used 82% / free ... / inodes ... / ok),
           and JSON carries a reasons[] array plus errors[]
```

`scripts/06-threshold-test.sh` grew from 8 to **10 assertions**: inverted free floors are refused,
and a `df` shim that fails only for the loopback mount proves failure isolation (root still
reported, scratch mount in `errors[]`, exit 3). 10/10 pass against the installed
`/usr/local/sbin/lab-storage-report`. Live NC `/` 33 % ok, `/mnt/labshare` 22 % ok, exit 0; Storage
22 % ok, exit 0; no loop device or scratch directory left behind.

Snapshots: `B06-done` → `B06-fix-done` on both VMs. Report: `reports/B06-storage-report.md`;
warnings pass: `reports/B06-WARNINGS.md`; issues #59–#62.

## 2026-12-01 — evidence convention (owner requirement)

Screenshot evidence is now part of "done". Captures are taken from the real run, saved as text, and
rendered to PNG by `scripts/render-evidence.py`; nothing is re-typed or hand-edited. Images live in
`docs/evidence/<TASK>/` and are embedded in the task report next to the claim they support.

```text
docs/evidence/README.md      rules, filename order, reproduction command, no-secrets rule
scripts/render-evidence.py   captured text -> terminal-style PNG (status tokens coloured)
docs/evidence/B06/           5 images: NC report, Storage report, JSON, 10/10 test, REASON column
```

B06 evidence is embedded in `reports/B06-storage-report.md` and referenced from
`reports/B06-WARNINGS.md`. The renderer was checked for: missing input (exit 1), empty input, and
all committed PNGs reopening with PIL. This convention applies to every task from B07 onward, and
the earlier tasks can be backfilled on request.
