# Linux Server Administration & Cloud Infrastructure Practical Roadmap

> **Execution order is mandatory:** complete **Part A first**, then complete **Part B**. These are two stages of one connected learning path, not two independent task lists. Part B builds on the Linux, networking, virtualisation, web hosting, security, backup, and monitoring skills established in Part A.

This README is written for a Pop!\_OS workstation used as the host computer. The practical servers should normally run inside virtual machines (VMs), rather than turning the Pop!\_OS desktop into the server being assessed.

---

## Table of contents

- [1. How the two parts fit together](#1-how-the-two-parts-fit-together)
- [2. Important rules and lab layout](#2-important-rules-and-lab-layout)
- [3. Pop!_OS host preparation](#3-pop_os-host-preparation)
- [4. Part A — complete first](#4-part-a--complete-first)
- [5. Part B — complete second](#5-part-b--complete-second)
- [6. Suggested dependency order](#6-suggested-dependency-order)
- [7. Evidence and verification checklist](#7-evidence-and-verification-checklist)
- [8. Troubleshooting](#8-troubleshooting)
- [9. Safety and cleanup](#9-safety-and-cleanup)

---

## 1. How the two parts fit together

### Part A — foundation practicals

Part A contains these 10 practical tasks:

| No. | Practical task | Skills established |
|---:|---|---|
| A1 | Create a virtual server: install Ubuntu Server in VirtualBox | Virtualisation, VM creation, server installation |
| A2 | Host a website: install Nginx and host a basic HTML website locally | Linux services, web server configuration, HTTP |
| A3 | Linux commands: create folders, users and groups, and manage permissions | Shell navigation, users, groups, ownership, permissions |
| A4 | Network testing: test DNS, IP addresses, ping and traceroute | IP addressing, DNS, connectivity diagnosis |
| A5 | Set up SSH: connect to the virtual server using SSH keys | Remote administration, key-based authentication |
| A6 | Install Docker: run a website inside a Docker container | Containers, images, ports, container lifecycle |
| A7 | Configure a firewall: use UFW to control access to the virtual server | Host firewall rules and service exposure |
| A8 | Create automatic backups: write a script to back up folders automatically | Shell scripting, archives, scheduled backups |
| A9 | Monitor a server: monitor CPU, RAM, disk usage and running services | Resource monitoring and service health |
| A10 | Build a mini cloud: run two virtual servers and connect them over a private virtual network | Multi-VM networking and basic infrastructure design |

### Part B — applied assignments

Part B contains these 15 assignments:

| No. | Assignment | Module | Difficulty |
|---:|---|---|---|
| B1 | Build a personal cloud using Nextcloud | WM-02 | Medium |
| B2 | Configure shared storage between two VMs | WM-02 | Medium |
| B3 | Create automated backups and test restoration | WM-02 | Easy |
| B4 | Encrypt a virtual disk and protect files | WM-02 | Medium |
| B5 | Set up a monitoring dashboard using Grafana | WM-02 | Medium |
| B6 | Create a storage capacity monitoring script | WM-02 | Easy |
| B7 | Deploy and troubleshoot a database server | WM-02 | Medium |
| B8 | Configure an Nginx reverse proxy | WM-02 | Medium |
| B9 | Secure Ubuntu using UFW and SSH keys | WM-03 | Easy |
| B10 | Implement user permissions and access control lists | WM-03 | Medium |
| B11 | Install and configure UFW and ClamAV instead of Fail2Ban | WM-03 | Medium |
| B12 | Perform a security audit of your own VM | WM-03 | Medium |
| B13 | Set up automatic security updates | WM-03 | Easy |
| B14 | Simulate and recover from a server failure | WM-03 | Hard |
| B15 | Create a security incident response report | WM-03 | Medium |

### The connection

Part A teaches the basic operations. Part B applies those operations to larger, more realistic infrastructure and security scenarios.

Examples:

- **A1 + A10 → B1 + B2:** create and network the VMs before building a personal cloud or sharing storage between them.
- **A2 + A6 → B7 + B8:** understand web hosting and containers before deploying a database-backed service or placing Nginx in front of services as a reverse proxy.
- **A3 → B10:** understand Linux users, groups, ownership and file modes before implementing more detailed access control with ACLs.
- **A4 + A5 + A7 → B9 + B11 + B12:** understand network connectivity, SSH and firewall rules before hardening and auditing a server.
- **A8 → B3 + B14:** create and understand backups before testing restoration and recovering from a simulated failure.
- **A9 → B5 + B6:** understand basic resource monitoring before building a Grafana dashboard and a storage-capacity monitoring script.
- **A3 + A7 + A8 → B4:** understand permissions, system access and backups before protecting virtual disks and sensitive files.

**Do not skip Part A because a Part B assignment looks familiar.** The later assignment may use the same technology, but it expects you to apply it in a more complete scenario.

---

## 2. Important rules and lab layout

### Recommended lab design

Use the Pop!\_OS computer as the host and create Ubuntu Server VMs in VirtualBox.

A simple layout is:

```text
Pop!_OS host computer
└── VirtualBox
    ├── Ubuntu Server VM 1
    │   ├── Nginx
    │   ├── SSH
    │   ├── UFW
    │   ├── Docker (when required)
    │   └── Lab services
    └── Ubuntu Server VM 2
        ├── Shared storage exercises
        ├── Private network exercises
        └── Additional services
```

Suggested starting resources (adjust to the computer's actual capacity):

| Resource | One Ubuntu Server VM |
|---|---|
| CPU | 2 virtual CPUs |
| RAM | 2 GB minimum; 4 GB is more comfortable |
| Disk | 25–40 GB dynamically allocated |
| Network | NAT for initial internet access |
| Second VM | Create when A10 requires it |

Do not allocate all host RAM or CPU cores to VMs. Keep enough resources available for Pop!\_OS.

### Suggested folder structure

Keep assignment evidence and scripts in one place on the Pop!\_OS host:

```text
~/Linux-Server-Lab/
├── README.md
├── scripts/
├── evidence/
│   ├── Part-A/
│   │   ├── A1/
│   │   ├── A2/
│   │   └── ...
│   └── Part-B/
│       ├── B1/
│       ├── B2/
│       └── ...
├── backups/
└── notes/
```

Create it with:

```bash
mkdir -p "$HOME/Linux-Server-Lab"/{scripts,backups,notes,evidence/Part-A,evidence/Part-B}

for task in A{1..10}; do
    mkdir -p "$HOME/Linux-Server-Lab/evidence/Part-A/$task"
done

for task in B{1..15}; do
    mkdir -p "$HOME/Linux-Server-Lab/evidence/Part-B/$task"
done
```

Save screenshots, command output, configuration notes and test results in the matching task folder. Do not store passwords or private SSH keys in your evidence folder or Git repository.

---

## 3. Pop!_OS host preparation

Pop!\_OS is Ubuntu-based, so the Debian/Ubuntu package commands below are suitable for preparing the host. Run host preparation on Pop!\_OS. Run server configuration commands inside the Ubuntu Server VM unless a step explicitly says **host**.

### 3.1 Update Pop!\_OS

Open a terminal:

```bash
sudo apt update
sudo apt upgrade
sudo reboot
```

### 3.2 Install basic lab utilities

```bash
sudo apt install -y \
  curl wget git unzip zip \
  openssh-client openssh-server \
  rsync tar acl \
  traceroute dnsutils iputils-ping \
  net-tools ufw \
  htop sysstat \
  ca-certificates gnupg
```

These packages provide common networking, SSH, backup, permissions and monitoring tools. Some tasks will use additional software inside the VMs.

### 3.3 Check hardware virtualisation support

```bash
lscpu | grep -E 'Virtualization|Architecture'
```

Also check whether the CPU exposes virtualisation flags:

```bash
grep -Eoc '(vmx|svm)' /proc/cpuinfo
```

A result greater than `0` normally means the CPU exposes Intel VT-x (`vmx`) or AMD-V (`svm`). If it returns `0`, check the computer's firmware/BIOS virtualisation setting and CPU support.

### 3.4 Install VirtualBox

Install VirtualBox using the official VirtualBox Linux instructions or the Pop!\_Shop if it is available for your Pop!\_OS release.

Official download and installation instructions:

- <https://www.virtualbox.org/wiki/Linux_Downloads>
- <https://www.virtualbox.org/manual/>

Do not blindly add an old repository or install a random `.deb` package. Select the package/repository that matches your Pop!\_OS/Ubuntu base release and follow the current official instructions.

After installation, open VirtualBox and create an Ubuntu Server VM. Download Ubuntu Server from:

- <https://ubuntu.com/download/server>

Use a supported Ubuntu Server LTS release unless your course specifies a particular version.

### 3.5 Optional host preparation script

The following script installs only the basic host utilities listed above. It does **not** install VirtualBox, create VMs, change firewall policy, or configure services.

Copy the whole block into a terminal:

```bash
mkdir -p "$HOME/Linux-Server-Lab/scripts"

cat > "$HOME/Linux-Server-Lab/scripts/prepare-popos-host.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -Eeuo pipefail

if [[ "${EUID}" -eq 0 ]]; then
  echo "Run this script as your normal user, not with sudo."
  exit 1
fi

if ! command -v apt >/dev/null 2>&1; then
  echo "This script is intended for Pop!_OS/Ubuntu-based systems using apt."
  exit 1
fi

echo "Updating package lists..."
sudo apt update

echo "Installing Linux lab utilities..."
sudo apt install -y \
  curl wget git unzip zip \
  openssh-client openssh-server \
  rsync tar acl \
  traceroute dnsutils iputils-ping \
  net-tools ufw \
  htop sysstat \
  ca-certificates gnupg

echo
echo "Host preparation complete."
echo "VirtualBox and Ubuntu Server VMs must be installed/configured separately."
SCRIPT

chmod +x "$HOME/Linux-Server-Lab/scripts/prepare-popos-host.sh"
"$HOME/Linux-Server-Lab/scripts/prepare-popos-host.sh"
```

---

## 4. Part A — complete first

Complete A1 through A10 in order. Keep evidence for every task.

### A1 — Create a virtual server

**Objective:** Install Ubuntu Server inside VirtualBox.

1. Download the Ubuntu Server ISO.
2. Create a new VirtualBox VM.
3. Attach the ISO and install Ubuntu Server.
4. Create a normal administrative user.
5. Install OpenSSH Server during installation if the installer offers the option.
6. Boot the VM and sign in.
7. Update the VM:

```bash
sudo apt update
sudo apt upgrade -y
```

**Verify:**

```bash
hostnamectl
ip address
lsblk
```

**Evidence:** VM settings, successful Ubuntu Server login, hostname, IP address and disk layout.

### A2 — Host a website with Nginx

Run inside Ubuntu Server VM 1:

```bash
sudo apt update
sudo apt install -y nginx
sudo systemctl enable --now nginx
systemctl status nginx --no-pager
```

Create a basic page:

```bash
echo '<!doctype html><html><head><title>Linux Lab</title></head><body><h1>My Linux server works!</h1></body></html>' \
  | sudo tee /var/www/html/index.html
```

Test locally:

```bash
curl -I http://localhost
curl http://localhost
```

If accessing it from the host, use the VM's reachable IP address or configure VirtualBox port forwarding. Do not expose the VM directly to the public internet for this exercise.

**Evidence:** Nginx service status and the website displayed in a browser or returned by `curl`.

### A3 — Linux commands, users, groups and permissions

Run inside the VM:

```bash
mkdir -p "$HOME/linux-practical"
sudo groupadd labteam
sudo useradd -m -s /bin/bash labuser
sudo usermod -aG labteam labuser

sudo chown -R "$USER":labteam "$HOME/linux-practical"
chmod 750 "$HOME/linux-practical"

id labuser
ls -ld "$HOME/linux-practical"
```

If `labteam` or `labuser` already exists, inspect it instead of creating a duplicate. Understand the difference between owner, group and other permissions.

**Evidence:** User/group information, directory ownership and permission output.

### A4 — Network testing

Run inside the VM:

```bash
ip address
ip route
ping -c 4 127.0.0.1
ping -c 4 1.1.1.1
getent hosts ubuntu.com
dig ubuntu.com
traceroute ubuntu.com
```

If `traceroute` is missing:

```bash
sudo apt install -y traceroute
```

A failed ping does not automatically prove that the network is broken: some networks block ICMP. Compare IP connectivity, DNS resolution and route information.

**Evidence:** IP configuration, route, DNS lookup and network test output.

### A5 — Set up SSH key authentication

On the Pop!\_OS **host**, create a key if you do not already have one:

```bash
ssh-keygen -t ed25519 -a 64
```

Do not overwrite an existing key unless you intend to replace it. Copy the public key to the VM (replace the example username and IP):

```bash
ssh-copy-id VM_USERNAME@VM_IP_ADDRESS
```

Connect:

```bash
ssh VM_USERNAME@VM_IP_ADDRESS
```

If `ssh-copy-id` is unavailable, install the OpenSSH client on the host or follow the manual public-key installation method in the OpenSSH documentation.

**Evidence:** Successful SSH connection using the key. Never submit or share the private key file (`id_ed25519`).

### A6 — Install Docker and run a website container

Run inside the Ubuntu Server VM:

```bash
sudo apt update
sudo apt install -y docker.io
sudo systemctl enable --now docker
sudo docker run hello-world
```

Run an Nginx container on port 8080:

```bash
sudo docker run -d \
  --name lab-nginx \
  --restart unless-stopped \
  -p 8080:80 \
  nginx:latest
```

Test and inspect:

```bash
sudo docker ps
curl -I http://localhost:8080
```

Stop and remove the test container when finished:

```bash
sudo docker rm -f lab-nginx
```

For a course or production deployment, pin a specific image version rather than relying on `latest`. Do not add your account to the `docker` group without understanding that membership grants root-equivalent control over the host.

**Evidence:** Docker version, `hello-world` output, running container and successful HTTP response.

### A7 — Configure UFW

**Warning:** If connected over SSH, allow SSH before enabling UFW or you may lock yourself out.

Inside the VM:

```bash
sudo ufw status verbose
sudo ufw allow OpenSSH
sudo ufw allow 80/tcp
sudo ufw enable
sudo ufw status numbered
```

Only allow port 8080 if you need to access the Docker test website remotely:

```bash
sudo ufw allow 8080/tcp
```

Remove that rule after the exercise if it is no longer required:

```bash
sudo ufw status numbered
sudo ufw delete RULE_NUMBER
```

Use the actual rule number shown by your system.

**Evidence:** UFW status and the allowed ports.

### A8 — Create automatic backups

Create a backup script inside the VM:

```bash
sudo mkdir -p /var/backups/linux-lab
mkdir -p "$HOME/scripts"

cat > "$HOME/scripts/backup-lab.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -Eeuo pipefail

SOURCE="${1:-$HOME/linux-practical}"
DESTINATION="${2:-$HOME/lab-backups}"

if [[ ! -d "$SOURCE" ]]; then
  echo "Source directory does not exist: $SOURCE" >&2
  exit 1
fi

mkdir -p "$DESTINATION"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE="$DESTINATION/backup-$TIMESTAMP.tar.gz"

tar -czf "$ARCHIVE" -C "$(dirname "$SOURCE")" "$(basename "$SOURCE")"
tar -tzf "$ARCHIVE" >/dev/null

echo "Backup created and archive integrity checked:"
echo "$ARCHIVE"
SCRIPT

chmod +x "$HOME/scripts/backup-lab.sh"
"$HOME/scripts/backup-lab.sh"
```

This is a simple demonstration backup. For real system backups, plan permissions, ownership, exclusions, retention, off-VM storage and recovery testing.

**Evidence:** Script, generated archive and successful archive listing.

### A9 — Monitor the server

Install monitoring utilities inside the VM:

```bash
sudo apt install -y htop sysstat
```

Useful commands:

```bash
top
htop
free -h
df -h
lsblk
uptime
systemctl --failed
systemctl --type=service --state=running
```

**Evidence:** CPU/process view, RAM usage, disk usage and service status.

### A10 — Build a mini cloud with two VMs

1. Create a second Ubuntu Server VM.
2. Give both VMs unique hostnames and IP addresses.
3. Configure a private VirtualBox network (for example, an Internal Network) for VM-to-VM communication.
4. Keep a separate NAT adapter if the VMs need internet access for updates.
5. Confirm that both VMs can reach one another over the private network.
6. Test SSH between the VMs.

Useful commands on each VM:

```bash
hostnamectl
ip address
ip route
ping -c 4 OTHER_VM_PRIVATE_IP
```

VirtualBox network modes behave differently. Use the VirtualBox manual to configure the same internal-network name on both VMs. Do not assume that a NAT address is directly reachable from another VM.

**Evidence:** Both VM configurations, private IP addresses, successful connectivity tests and SSH connection.

**Part A completion gate:** Do not start Part B until A1–A10 have been completed, tested and documented. Make snapshots of the working VMs before making major changes in Part B.

---

## 5. Part B — complete second

Part B uses the VMs and skills from Part A. Some assignments may require additional packages or configuration. Install and configure those inside the appropriate VM, not automatically on the Pop!\_OS host.

### B1 — Build a personal cloud using Nextcloud

**Builds on:** A1, A2, A3, A5, A7, A8 and A10.

- Use a VM as the Nextcloud server.
- Plan storage capacity and a separate database where required by the chosen deployment method.
- Restrict access to the lab network while testing.
- Configure accounts and permissions.
- Test file upload, download and access from a second VM or browser.
- Back up the application data and database consistently.

Do not treat a running Nextcloud page as proof that backups or recovery work.

### B2 — Configure shared storage between two VMs

**Builds on:** A1, A3, A4, A5 and A10.

- Use the two-VM private network.
- Choose a sharing method suitable for the assignment (for example, NFS or Samba).
- Configure the server-side export/share.
- Configure the client VM to mount it.
- Test read/write access with the intended users.
- Verify ownership, permissions and behaviour after a reboot.

Do not expose file-sharing ports to public networks.

### B3 — Create automated backups and test restoration

**Builds on:** A3 and A8.

- Define what must be backed up.
- Create a repeatable backup schedule.
- Keep backups separate from the original data.
- Restore to a separate test directory or VM.
- Compare restored files with the originals.
- Record the recovery steps and result.

A backup is not proven until a restore has been tested.

### B4 — Encrypt a virtual disk and protect files

**Builds on:** A1, A3, A7 and A8.

- Take a VM snapshot and a separate backup first.
- Choose an encryption method supported by the VM and course requirements.
- Follow the tool's documented procedure.
- Store recovery keys securely and separately from the encrypted data.
- Test access after a controlled shutdown and restart.

Never experiment with disk encryption on your only copy of important data.

### B5 — Set up a monitoring dashboard using Grafana

**Builds on:** A9 and A10.

- Decide which VM or services will be monitored.
- Deploy Grafana and an appropriate metrics source/collector.
- Configure data sources.
- Build panels for CPU, memory, disk and service availability.
- Generate safe test load and confirm that the dashboard updates.
- Restrict dashboard access to authorised lab users.

Grafana is the dashboard; it needs a data source to collect and display useful metrics.

### B6 — Create a storage capacity monitoring script

**Builds on:** A3, A8 and A9.

A basic Linux storage report can be produced with:

```bash
df -h
df -P /
du -sh "$HOME"
```

Your completed script should report filesystem capacity, used space, available space and percentage used. Test it against a known threshold and explain how the threshold is calculated. Do not delete files automatically as part of the monitoring script.

### B7 — Deploy and troubleshoot a database server

**Builds on:** A1, A2, A3, A4, A5 and A6.

- Select the database required by the assignment.
- Install it on a dedicated VM or deploy it in a container.
- Create a database and a restricted application user.
- Test local connectivity first.
- Configure remote access only if required, and restrict it to the private lab network.
- Test service status, logs, authentication and backup/restore.

Do not expose a database port to the public internet.

### B8 — Configure an Nginx reverse proxy

**Builds on:** A2, A4, A5, A6 and A10.

- Run a backend web service on a private address or local port.
- Configure Nginx to accept client requests.
- Forward requests to the backend using `proxy_pass`.
- Test the configuration before reloading Nginx:

```bash
sudo nginx -t
sudo systemctl reload nginx
```

- Check response headers, application behaviour and logs.
- Keep backend services private where possible.

A reverse proxy is not the same as simply serving a static HTML file.

### B9 — Secure Ubuntu using UFW and SSH keys

**Builds on:** A4, A5 and A7.

- Confirm key-based SSH access works.
- Identify the ports the server actually needs.
- Allow only required inbound traffic.
- Test access from an authorised machine.
- Review firewall status and SSH configuration.
- Keep an existing recovery console/session available while testing firewall or SSH changes.

Do not disable password authentication until key-based access has been tested and a recovery method is available.

### B10 — Implement user permissions and access control lists

**Builds on:** A3.

Useful commands:

```bash
getfacl /path/to/directory
setfacl -m u:USERNAME:rwx /path/to/directory
setfacl -m g:GROUPNAME:rx /path/to/directory
```

Replace the example names and paths with your lab values. Test access as the intended user. Record the difference between standard Unix permissions and ACL entries.

### B11 — Install and configure Fail2ban

**Builds on:** A5 and A7.

Install inside the Ubuntu Server VM:

```bash
sudo apt update
sudo apt install -y fail2ban
sudo systemctl enable --now fail2ban
sudo fail2ban-client status
```

Review the SSH jail and the installed configuration documentation before enabling or changing a jail. Use local override files rather than editing package-managed defaults. Test carefully so that your own administration IP is not accidentally banned.

### B12 — Perform a security audit of your own VM

**Builds on:** A3, A4, A5, A7 and A9.

Audit only systems you own or have explicit permission to assess.

Review:

- Installed packages and pending updates.
- Running services and listening ports.
- User accounts, groups and sudo privileges.
- SSH configuration and authentication.
- UFW rules.
- File and directory permissions.
- Logs and failed login attempts.
- Backup availability and restore evidence.

Useful commands:

```bash
sudo ss -tulpn
systemctl --failed
sudo ufw status verbose
getent passwd
getent group
sudo journalctl -p warning -b
```

Document findings, risk, evidence and recommended corrective actions. Do not scan third-party systems.

### B13 — Set up automatic security updates

**Builds on:** A1 and A9.

Install and inspect unattended upgrades:

```bash
sudo apt update
sudo apt install -y unattended-upgrades
sudo dpkg-reconfigure unattended-upgrades
```

Review the configuration and logs. Understand that automatic updates can require service restarts or reboots. Keep VM snapshots and backups before significant changes.

### B14 — Simulate and recover from a server failure

**Builds on:** A8, A9, A10, B3 and B5.

Use a disposable VM or snapshot. Do not intentionally damage your Pop!\_OS host or a VM containing important data.

Suggested controlled exercise:

1. Record the VM's normal state and services.
2. Take a snapshot and create a separate backup.
3. Choose a reversible failure scenario, such as stopping a non-critical lab service.
4. Detect and document the failure using service status, logs and monitoring.
5. Restore the service or recover the VM using your documented procedure.
6. Verify that the service and data work again.
7. Record recovery time, data loss (if any), root cause and lessons learned.

Do not simulate disk corruption or delete system files on a machine that contains important work.

### B15 — Create a security incident response report

**Builds on:** B9, B11, B12, B13 and B14.

Write a report based on your controlled lab exercise or a clearly identified scenario. Include:

- Executive summary.
- Scope and affected lab systems.
- Incident timeline.
- Detection and evidence.
- Impact assessment.
- Containment actions.
- Eradication and recovery actions.
- Validation that services are safe to return to use.
- Lessons learned and preventative recommendations.

Keep the report factual. Clearly distinguish observed evidence from assumptions.

---

## 6. Suggested dependency order

The assignment numbering is retained from the supplied task lists. The following order shows the practical dependencies; it does not replace the requirement to finish all of Part A before starting Part B.

| Stage | Complete | Why |
|---|---|---|
| Foundation | A1–A4 | Build the VM and learn Linux and networking |
| Remote access and controls | A5–A7 | Establish SSH, Docker and firewall fundamentals |
| Operations | A8–A9 | Establish backups and monitoring |
| Multi-server lab | A10 | Prepare the two-VM environment |
| Cloud and storage | B1–B4 | Apply VM, permissions, networking and backup knowledge |
| Monitoring and services | B5–B8 | Build dashboards, scripts, databases and reverse proxy |
| Security | B9–B13 | Harden, audit and maintain Ubuntu |
| Recovery and reporting | B14–B15 | Demonstrate recovery and communicate incident handling |

Some Part B assignments can be worked on in a different order once their prerequisites are met. For example, B6 can be done before B5, but both rely on the monitoring and Linux fundamentals from Part A.

---

## 7. Evidence and verification checklist

For **every** task, save:

- [ ] A short explanation of what you configured.
- [ ] Commands used (remove passwords, tokens and private information).
- [ ] Screenshots or terminal output proving the result.
- [ ] A successful test, not only an installation screenshot.
- [ ] Any errors encountered and how you resolved them.
- [ ] A note explaining how the task connects to earlier tasks.

Before moving from Part A to Part B:

- [ ] A1: Ubuntu Server VM boots and works.
- [ ] A2: Nginx serves a test page.
- [ ] A3: users, groups and permissions have been tested.
- [ ] A4: IP, route and DNS tests have been completed.
- [ ] A5: SSH key login works.
- [ ] A6: Docker container runs and serves a test page.
- [ ] A7: UFW rules are understood and verified.
- [ ] A8: backup archive is created and can be inspected.
- [ ] A9: CPU, RAM, disk and services can be checked.
- [ ] A10: two VMs communicate over a private network.

Before submitting Part B, verify each service, permission, backup, restore, dashboard or security control against its own objective.

---

## 8. Troubleshooting

### `sudo: command not found` or package installation fails

Confirm you are using Ubuntu Server and that the VM has network connectivity:

```bash
ip address
ip route
getent hosts ubuntu.com
```

Then retry:

```bash
sudo apt update
```

### SSH connection fails

Check the server service:

```bash
sudo systemctl status ssh
sudo ss -tulpn | grep ':22'
```

Check the VM IP address and VirtualBox network mode. Confirm UFW permits SSH:

```bash
sudo ufw status verbose
```

### Nginx does not start

Check configuration and logs:

```bash
sudo nginx -t
sudo systemctl status nginx --no-pager
sudo journalctl -u nginx -n 50 --no-pager
```

Another service may already be using port 80:

```bash
sudo ss -tulpn | grep ':80'
```

### Docker container cannot be reached

Check the container and port mapping:

```bash
sudo docker ps
sudo docker logs CONTAINER_NAME
sudo ss -tulpn
```

Confirm the VM firewall and VirtualBox network settings permit the intended connection.

### The two VMs cannot communicate

Check that both VMs use the same VirtualBox Internal Network name, that each has a private IP address in the same subnet, and that the guest firewalls permit the test traffic.

```bash
ip address
ip route
```

### UFW blocks SSH

Use the VirtualBox console to access the VM, then inspect and correct the firewall rules:

```bash
sudo ufw status numbered
sudo ufw allow OpenSSH
```

Do not rely on an SSH connection as your only recovery route while changing firewall rules.

### A service fails after configuration changes

Check the configuration test, service status and logs before changing more settings:

```bash
sudo systemctl status SERVICE_NAME --no-pager
sudo journalctl -u SERVICE_NAME -n 100 --no-pager
```

Replace `SERVICE_NAME` with the actual service name.

---

## 9. Safety and cleanup

- Use isolated VMs for practical work. Do not experiment on your daily Pop!\_OS installation.
- Take VM snapshots before major configuration changes, but do not treat snapshots as a substitute for independent backups.
- Keep a separate copy of important backups.
- Do not publish passwords, API tokens, SSH private keys, recovery keys or personal data in screenshots or Git repositories.
- Do not expose SSH, databases, Nextcloud or file-sharing services to the public internet unless the assignment explicitly requires a properly secured deployment.
- Only audit systems you own or are authorised to test.
- Review commands before running them with `sudo`.
- Avoid copying commands that delete files or rewrite disks unless you understand their exact effect.
- When an assignment specifies a particular Ubuntu version, software version, network mode or assessment method, follow the course specification over this general guide.

---

## Final instruction

**Part A is the foundation. Part B is the continuation. Complete, test and document A1–A10 first; then use the same lab environment and accumulated skills to complete B1–B15.** Keep the two parts connected in your notes and evidence so that the progression is clear. Use scripts to make things alot easier for you to complete and not burn your tokens faster. Be concise and make sure to troubleshoot the work to fix any error .
