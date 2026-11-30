# A05 — SSH key access and hardening

**Phase:** A (Fundamentals) · **Difficulty:** Medium · **Date:** 2026-11-24
**Targets:** `nc-server` (2201), `storage-server` (2202) · **Status:** ✅ Done and verified
**Snapshots:** `A05-pre`, `A05-done` on both VMs

---

## 1. Objective

Replace password logins with a dedicated key, make `ssh nc` / `ssh storage` work from the host,
and harden sshd — without locking myself out, and with proof that password and root logins are
actually refused.

## 2. The key

```bash
ssh-keygen -t ed25519 -a 100 -f ~/.ssh/lab_ed25519 -C "sysadmin-lab-2026-11-24"
```

| Property | Value |
|---|---|
| Type | ED25519 (256-bit), 100 KDF rounds, empty passphrase (non-interactive lab automation) |
| Private key | `~/.ssh/lab_ed25519` (`600`), **stays on the host**, not in the project, not in git |
| Public key | `~/.ssh/lab_ed25519.pub` |
| Fingerprint | `SHA256:d8sBU8n6kzhvxNgJd1E62cslAIVAWRosnr4V1Yu9e/4` |
| Installed on | both VMs via `ssh-copy-id` → `~/.ssh/authorized_keys` |

## 3. Host client config (`~/.ssh/config`)

```
Host nc
    HostName 127.0.0.1
    Port 2201
    User labadmin
    IdentityFile ~/.ssh/lab_ed25519
    IdentitiesOnly yes
    StrictHostKeyChecking accept-new
    ServerAliveInterval 30

Host storage
    HostName 127.0.0.1
    Port 2202
    User labadmin
    IdentityFile ~/.ssh/lab_ed25519
    IdentitiesOnly yes
    StrictHostKeyChecking accept-new
    ServerAliveInterval 30
```

`IdentitiesOnly yes` stops ssh from offering every key in the agent; it uses only the lab key.

## 4. Hardening (`/etc/ssh/sshd_config.d/00-lab-hardening.conf`)

```sshconfig
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AllowUsers labadmin
```

**Why `00-` and not `99-`:** Ubuntu ships `/etc/ssh/sshd_config.d/50-cloud-init.conf` containing
`PasswordAuthentication yes`. sshd processes the drop-ins in lexical order and **keeps the first value
it reads** for a keyword, so a `99-*` file silently loses. `00-` is read first and wins. Verified with
`sshd -T` (the resolved configuration, not the file text).

## 5. Lockout safety

Before reloading sshd, a multiplexed ControlMaster session was opened to each VM:

```bash
ssh -M -S /tmp/lab-nc.sock -fN -i ~/.ssh/lab_ed25519 -p 2201 labadmin@127.0.0.1
```

`systemctl reload ssh` (not `restart`) keeps established sessions alive, so if the new configuration
had broken key auth the still-open master could have reverted the file. After verification both
masters were closed with `-O exit`.

## 6. Verification

| Check | Command | Result |
|---|---|---|
| key login (alias) | `ssh -o BatchMode=yes nc 'hostname; whoami'` | `nc-server` / `labadmin` / `KEY_OK` |
| key login (alias) | `ssh -o BatchMode=yes storage ...` | `storage-server` / `labadmin` / `KEY_OK` |
| password refused | `ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no -o BatchMode=yes nc true` | `Permission denied (publickey).` |
| password refused (VM2) | same against `storage` | `Permission denied (publickey).` |
| root refused | `ssh -i ~/.ssh/lab_ed25519 root@127.0.0.1 -p 2201` | `Permission denied (publickey).` |
| effective config VM1 | `sshd -T \| grep ...` | `passwordauthentication no`, `permitrootlogin no`, `allowusers labadmin`, `kbdinteractiveauthentication no` |
| effective config VM2 | same | identical |
| reload result | `sshd -t && systemctl reload ssh` | `RELOADED` on both |

Note the error message changed shape after hardening: the server no longer offers `password` at all, so
the client reports `Permission denied (publickey)` — that absence of `password` in the list is itself
the proof the setting took effect.

## 7. Tooling updated

`scripts/lab.sh` now prefers the key (`-i ~/.ssh/lab_ed25519 -o IdentitiesOnly=yes`) and keeps the
askpass helper only as a bootstrap fallback for a freshly built VM. `sudo` inside the VM still asks for
the account password, which is fed on stdin — login is key-only, privilege escalation is not.

## 8. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | A `99-lab-hardening.conf` would have left password auth enabled | `50-cloud-init.conf` sets `PasswordAuthentication yes`; sshd keeps the first value in lexical order | renamed to `00-lab-hardening.conf`; verified with `sshd -T` |
| 2 | `ssh-copy-id` needed a password with no TTY | interactive by default | the existing `SSH_ASKPASS_REQUIRE=force` helper supplied it; key-only login was then tested before hardening |

Recorded in `ISSUES.md` (#11).

## 9. What I learned

Two things that are easy to get wrong and expensive to discover in production. First, **sshd's
first-value-wins rule**: adding a hardening file is not enough — its name decides whether it is read
before cloud-init's permissive default, so `00-` beats `99-` and `sshd -T` is the only trustworthy
check (the file existing proves nothing). Second, **don't harden the door while standing outside it**:
opening a control-master session before the reload gives a live channel that survives the change, so a
mistake costs seconds instead of a VM rebuild. The test that mattered most was the negative one —
`PasswordAuthentication no` is only real when a password login returns `Permission denied (publickey)`.
