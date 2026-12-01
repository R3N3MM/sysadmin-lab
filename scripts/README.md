# scripts/ — lab toolkit

Everything repetitive lives here so tasks don't re-write the same VBox/SSH plumbing.
**`lab.sh` is the single entry point** — if something breaks, fix it here, not in a one-off command.

## Quick use

```bash
cd ~/Desktop/projects/sysadmin-lab

./scripts/lab.sh status            # VM state, host forwards, site check, autostart unit
./scripts/lab.sh up                # start both VMs headless (idempotent)
./scripts/lab.sh down              # graceful ACPI shutdown of both
./scripts/lab.sh ssh  nc 'hostname'
./scripts/lab.sh ssh  storage 'df -h'
./scripts/lab.sh sudo nc 'apt-get update -q'      # password via stdin, never argv
./scripts/lab.sh scp  nc ./file.conf /tmp/file.conf
# scp note: use an absolute remote path (e.g. /home/labadmin/file). A remote
# `~` can be resolved against the LOCAL home by some scp/OpenSSH combinations.
./scripts/lab.sh ip   nc                          # labnet address
./scripts/lab.sh snap nc A05-pre "before ssh hardening"
./scripts/lab.sh snaps nc
```

VM aliases: `nc` = `"NC Server"` (port 2201), `storage` = `"Storage Server"` (port 2202).

## How it works (and the rules it enforces)

| Concern | Mechanism |
|---|---|
| Passwords | read at runtime from `secrets.env` (600); used with `sudo -S` on **stdin**. Never printed, never in argv or LOG.md. |
| SSH auth | `scripts/ssh_askpass.sh` + `SSH_ASKPASS_REQUIRE=force`, so no TTY is needed. |
| Host keys | pinned in `.ssh/known_hosts` (project-local). On a **reinstall** the key changes and ssh will refuse password auth — clear it with `ssh-keygen -f .ssh/known_hosts -R '[127.0.0.1]:2201'`. |
| Autostart | `~/.config/systemd/user/vbox-lab.service` (copy in `configs/`), enabled + `linger` so it runs at boot without login. `up` calls the same script. |
| Snapshots | `lab.sh snap/snaps` wraps `VBoxManage snapshot`. |

## Maintenance checklist

Run this whenever something behaves oddly:

```bash
./scripts/lab.sh status                 # 1. are the VMs up? is 8080 serving?
VBoxManage list runningvms              # 2. duplicates / aborted state
journalctl --user -u vbox-lab.service -n 30 --no-pager   # 3. autostart unit problems
ss -ltnp | grep -E '2201|2202|8080'     # 4. port owned by someone else?
ssh-keygen -f .ssh/known_hosts -R '[127.0.0.1]:2201'     # 5. after a VM reinstall
```

Known maintenance notes:

- **Host reboot** → `vbox-lab.service` starts both VMs automatically (linger is on). If it did not,
  `journalctl --user -u vbox-lab.service` shows why; `./scripts/lab.sh up` is the manual fallback.
- **Host port taken** (e.g. 8080 by a Docker stack) → VBox cannot bind and traffic silently goes to the
  other process. `ss -ltnp | grep 8080` identifies the owner; pick another host port with
  `VBoxManage controlvm "NC Server" natpf1 ...`.
- **VM reinstalled / host key changed** → `Permission denied (publickey,password)` with no prompt means a
  stale known_hosts entry; remove it as above.
- **`Connection refused` on 2201/2202** → VM is down or still booting; `lab.sh up`, then `lab.sh status`.

## Files

| File | Purpose |
|---|---|
| `lab.sh` | control-plane entry point (status/up/down/ssh/sudo/scp/ip/snap) |
| `ssh_askpass.sh` | feeds the labadmin password to ssh without a TTY |
| `vbox-lab-start.sh` | idempotent start used by the systemd unit and `lab.sh up` |
| `03-setup-users-perms.sh` | A03 task artifact (groups/users/dirs/permissions) |
| `03-test-perms.sh` | A03 task artifact (16-case permission matrix) |
| `06-storage-report.sh` | B06 storage capacity report (per-mount, read-only; `--json`, `--quiet`, exit 0/1/2/3) |
| `06-threshold-test.sh` | B06 10-case threshold test on a disposable 512 MiB loopback ext4, including failure isolation |
| `render-evidence.py` | render captured command output to a terminal-style PNG for `docs/evidence/` |

Task artifacts are kept for the reports and can be re-run; the toolkit is what future tasks should use.
