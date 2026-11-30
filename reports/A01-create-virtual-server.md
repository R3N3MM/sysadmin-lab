# A01 — Create a virtual server

**Phase:** A (Fundamentals) · **Difficulty:** Easy · **Date:** 2026-11-23
**Host:** Pop!_OS 24.04 LTS · VirtualBox 7.2.22 · user `renemoralesmartinez` (member of `vboxusers`)
**Status:** ✅ Done and verified · **Snapshots:** `A01-done` on both VMs

---

## 1. Objective

Build the two Ubuntu Server 24.04 LTS VMs the whole lab depends on — `nc-server` and
`storage-server` — completely unattended and headless, with:

- official ISO downloaded and SHA256-verified,
- 2 vCPU / 4 GB / 40 GB and 1 vCPU / 2 GB / 20 GB respectively,
- Adapter 1 = NAT (internet + SSH port-forward), Adapter 2 = host-only `labnet` with static IPs,
- OpenSSH installed, hostnames and `labadmin` user set at install time,
- both patched and able to reach the internet, the host and each other.

## 2. Design decisions

| Decision | Why |
|---|---|
| Host-only network instead of internal network | The host must be able to `curl 192.168.56.11` (A02/A07) and run `nmap` (B09). Internal-only would hide the VMs from the host. |
| `labnet` = VirtualBox device `vboxnet0` | Host-only devices cannot be renamed; the name `labnet` is used in all documentation and diagrams. |
| Labnet DHCP **disabled** | Static addressing is required by the brief; a stray VirtualBox DHCP server was handing out `.101`. |
| NAT SSH forwards bound to `127.0.0.1` | Keeps SSH off the physical LAN; only the local user can reach ports 2201/2202. |
| Password fed to the installer via **stdin** (`--user-password-file=stdin`) | Never appears in argv, shell history or LOG.md. |
| Dynamic VDI disks | 60 GB is the maximum size, not allocated up front (host has 451 GB free). |
| Custom autoinstall template | VirtualBox's stock Ubuntu template does **not** install `openssh-server`; ours does. |

## 3. Commands used (secrets redacted)

```bash
# 3.1 checksum
sha256sum -c <(grep 'ubuntu-24.04.5-live-server-amd64.iso' SHA256SUMS)   # -> OK

# 3.2 private network
VBoxManage hostonlyif create                 # vboxnet0: 192.168.56.1/24
VBoxManage dhcpserver modify --ifname vboxnet0 --disable

# 3.3 VM definitions (nc-server shown; storage-server identical with 1/2048/20480 and forward 2202)
VBoxManage createvm --name nc-server --ostype Ubuntu24_LTS_64 --register
VBoxManage createmedium disk --filename "$HOME/VirtualBox VMs/nc-server/nc-server.vdi" --size 40960 --variant Standard
VBoxManage storagectl nc-server --name SATA --add sata --controller IntelAhci --portcount 2 --bootable on
VBoxManage storageattach nc-server --storagectl SATA --port 0 --device 0 --type hdd \
  --medium "$HOME/VirtualBox VMs/nc-server/nc-server.vdi"
VBoxManage modifyvm nc-server --cpus 2 --memory 4096 --vram 16 --graphicscontroller vmsvga \
  --firmware bios --ioapic on --pae on --nestedpaging on --rtcuseutc on \
  --nic1 nat --nictype1 82540EM \
  --nic2 hostonly --hostonlyadapter2 vboxnet0 --nictype2 82540EM \
  --audio-enabled off --clipboard-mode disabled --draganddrop disabled \
  --boot1 dvd --boot2 disk \
  --natpf1 "ssh,tcp,127.0.0.1,2201,,22" \
  --natpf1 "http,tcp,127.0.0.1,8080,,80" \
  --natpf1 "app,tcp,127.0.0.1,8081,,8081"

# 3.4 unattended install (same command for storage-server, port 2202 / hostname storage-server.lab)
grep '^LABADMIN_PW=' ../secrets.env | cut -d= -f2- | VBoxManage unattended install nc-server \
  --iso=ubuntu-24.04.5-live-server-amd64.iso \
  --user=labadmin --user-password-file=stdin --full-user-name="Lab Admin" \
  --locale=en_US --country=US --time-zone=Africa/Johannesburg \
  --hostname=nc-server.lab --no-install-additions \
  --script-template="$LAB/configs/ubuntu-autoinstall-user-data" \
  --start-vm=headless

# 3.5 static labnet IP (per VM, over SSH; enp0s3 keeps DHCP/NAT for internet)
scp configs/netplan-60-labnet-nc-server.yaml labadmin@127.0.0.1:/tmp/60-labnet.yaml
ssh ... "sudo -S bash -c 'install -m 600 -o root -g root /tmp/60-labnet.yaml /etc/netplan/60-labnet.yaml &&
  printf \"network: {config: disabled}\n\" > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg && netplan apply'"

# 3.6 patching
ssh ... "sudo -S bash -c 'apt-get update -q && apt-get -y full-upgrade'"

# 3.7 snapshots
VBoxManage snapshot nc-server      take A01-done --description "..."
VBoxManage snapshot storage-server take A01-done --description "..."
```

Full transcript with timestamps and reasons: `LOG.md`.

## 4. Verification output

| Check | Command | Result |
|---|---|---|
| ISO integrity | `sha256sum -c SHA256SUMS` | `ubuntu-24.04.5-live-server-amd64.iso: OK` (97f3d7ff…0fd8) |
| Headless boot | `VBoxManage showvminfo <vm> --machinereadable` | both `VMState="running"` |
| OS | `grep PRETTY /etc/os-release` | `Ubuntu 24.04.5 LTS` on both |
| Hostname | `hostname` | `nc-server`, `storage-server` |
| Static IP | `ip -brief addr show enp0s8` | `192.168.56.11/24`, `192.168.56.12/24` |
| Internet VM1 | `curl -o /dev/null -w %{http_code} https://ubuntu.com` | `200` |
| Internet VM2 | same | `200` |
| DNS | `getent hosts archive.ubuntu.com` | resolves (A and AAAA) |
| Ping VM1 → VM2 | `ping -c3 192.168.56.12` | 3/3 received, 0% loss, avg 0.53 ms |
| Ping VM2 → VM1 | `ping -c3 192.168.56.11` | 3/3 received, 0% loss, avg 0.66 ms |
| Ping host → both | `ping -c2 192.168.56.11 / .12` | 0% loss |
| Routing | `ip route` | default via 10.0.2.2 (NAT); 192.168.56.0/24 on enp0s8 |
| Patching | `/var/run/reboot-required` | absent on both; kernel 6.8.0-151-generic |
| Snapshots | `VBoxManage snapshot <vm> list` | `A01-done` current on both |

## 5. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | `Incomplete hostname 'nc-server' - must include both a name and a domain` | VBoxManage requires an FQDN for `--hostname` | used `nc-server.lab`; Ubuntu still sets the short hostname `nc-server` |
| 2 | `nc -z 127.0.0.1 2201` reported SSH up after 15 s | the live installer answers TCP/22 during install (and VBox NAT completes the host-side handshake) | readiness probe changed to an authenticated `ssh ... hostname` |
| 3 | `Permission denied (publickey,password)`, no password prompt | host key cached from the live installer; changed key = suspected MITM, so ssh disables password auth | `ssh-keygen -R '[127.0.0.1]:2201'`, reconnect with `accept-new`; repeated for 2202 |
| 4 | `enp0s8` came up as `192.168.56.101` | a VirtualBox DHCP server was enabled on vboxnet0 even though the interface reported "DHCP: Disabled" | `VBoxManage dhcpserver modify --ifname vboxnet0 --disable`, then static netplan |
| 5 | Stock Ubuntu autoinstall had no `openssh-server` | VirtualBox's template only installs OpenSSH when guest additions are requested | custom `configs/ubuntu-autoinstall-user-data` with `ssh.install-server: true` + `packages: [openssh-server]` |

Also recorded in `ISSUES.md` (#3–#6).

## 6. Notes for later phases

- `labadmin` has password sudo. Automation uses `sudo -S` with the password on **stdin** (never argv).
  A05 will add key-based SSH and disable password auth; from then on no password is needed for login.
- VM1 has unused forwards already reserved: `8080` (A02), `8081` (A06). Add more with
  `VBoxManage controlvm <vm> natpf1 "name,tcp,127.0.0.1,HOSTPORT,,GUESTPORT"` while running.
- Host RAM is the bottleneck (13 containers use ~11 GB; swap was active during installs). If a later
  task feels slow, stopping unused Docker stacks is the cheapest fix.

## 7. What I learned

An "unattended" install is only unattended once every input is actually correct: VirtualBox wanted a
fully-qualified hostname, not just the machine name, and its stock Ubuntu answer file leaves out the
SSH server — two small omissions that stop the whole automation chain. The bigger lesson was about
**trust and verification**: a port being open does not mean the machine is ready (the installer's live
environment was answering), and a changed SSH host key does not just warn — it makes the client refuse
password logins to protect you from a man-in-the-middle. Both problems look like "wrong password" until
you read the verbose output. Verifying each layer separately — ISO checksum, VM state, login, IP,
internet, then VM-to-VM ping — turned three confusing failures into three one-line fixes, and taking a
snapshot right after the checks pass means every later mistake costs minutes instead of a reinstall.
