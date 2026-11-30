# A03 — Linux commands: folders, users, groups, permissions

**Phase:** A (Fundamentals) · **Difficulty:** Easy · **Date:** 2026-11-24
**Target:** `nc-server` (192.168.56.11) · **Status:** ✅ 16/16 tests pass · **Snapshot:** `A03-done`

---

## 1. Objective

Model a small project team with real Unix accounts and prove, by acting as each user, that the
permission model behaves exactly as specified — including the actions that must **fail**.

- group `developers` → alice, carol
- group `readers` → bob, carol
- `/srv/projects/shared` — developers `rwx`, readers `r-x`, others none, **setgid**
- `/srv/projects/private` — owner only
- `/srv/projects/public` — everyone read-only

Scripts: `scripts/03-setup-users-perms.sh`, `scripts/03-test-perms.sh`.

## 2. Design: how "two groups, different rights" is implemented

Classic Unix permissions have one owner and one group per file, so `chmod` alone cannot give
`developers` `rwx` and `readers` `r-x` at the same time. The solution used here is the standard one:

```
/srv/projects/shared  root:developers  2770
      ├── owner root        rwx
      ├── group developers  rwx        (chmod g+rwx)
      ├── ACL readers       r-x        (setfacl -m g:readers:r-x)
      └── others            ---
```

The leading `2` in `2770` is the **setgid bit**: files and subdirectories created inside inherit the
directory's group (`developers`) instead of the creator's primary group, and subdirectories keep
setgid too. That is what makes a shared team folder actually usable — a file alice creates is
group-readable by the whole developers group without manual `chgrp`.

## 3. Commands used

```bash
groupadd -f developers; groupadd -f readers
useradd -m -s /bin/bash alice && usermod -aG developers alice
useradd -m -s /bin/bash bob   && usermod -aG readers    bob
useradd -m -s /bin/bash carol && usermod -aG developers,readers carol

mkdir -p /srv/projects/{shared,private,public}
chown root:developers /srv/projects/shared
chmod 2770 /srv/projects/shared
setfacl -m g:readers:r-x /srv/projects/shared

chown labadmin:labadmin /srv/projects/private
chmod 700 /srv/projects/private

chown root:root /srv/projects/public
chmod 755 /srv/projects/public
chmod 755 /srv/projects
```

The users have **no passwords** (`useradd` without `passwd`) — they exist only to be impersonated with
`sudo -u`, which is exactly how the tests exercise them. No credentials were created for them.

## 4. Resulting state

```
drwxr-xr-x  root     root        /srv/projects
drwx------  labadmin labadmin    /srv/projects/private
drwxr-xr-x  root     root        /srv/projects/public
drwxrws---+ root     developers  /srv/projects/shared
```

```
# getfacl /srv/projects/shared
# owner: root
# group: developers
# flags: -s-
user::rwx
group::rwx
group:readers:r-x
mask::rwx
other::---
```

## 5. Verification — real actions as each user

| # | Action | User (groups) | Expected | Actual | Result |
|---|---|---|---|---|---|
| 1 | create file in `shared` | alice (developers) | allowed | allowed | PASS |
| 2 | create file in `shared` | bob (readers) | denied | denied | PASS |
| 3 | create file in `shared` | carol (both) | allowed | allowed | PASS |
| 4 | read alice's file in `shared` | bob (readers) | allowed | allowed | PASS |
| 5 | delete alice's file in `shared` | bob (readers) | denied | denied | PASS |
| 6 | list `shared` | bob (readers) | allowed | allowed | PASS |
| 7 | list `private` | alice | denied | denied | PASS |
| 8 | list `private` | bob | denied | denied | PASS |
| 9 | list `private` | carol | denied | denied | PASS |
| 10 | read `public/readme.txt` | alice | allowed | allowed | PASS |
| 11 | read `public/readme.txt` | bob | allowed | allowed | PASS |
| 12 | read `public/readme.txt` | carol | allowed | allowed | PASS |
| 13 | write to `public` | alice | denied | denied | PASS |
| 14 | delete `public/readme.txt` | bob | denied | denied | PASS |
| 15 | traverse `/srv/projects` | alice | allowed | allowed | PASS |
| 16 | write `/srv/projects` itself | bob | denied | denied | PASS |

Setgid proof: `stat -c '%G' /srv/projects/shared/alice-file.txt` → `developers`
(alice's primary group is `alice`, so the file group came from the directory).

Final line from the test script: `RESULT: 16 passed, 0 failed`.

## 6. Permissions table (the model, in one view)

| Path | Owner | Group | Mode | Meaning |
|---|---|---|---|---|
| `/srv/projects` | root | root | `755` | traversable by everyone, writable by root |
| `shared/` | root | developers | `2770` + ACL | team workspace: dev full, readers read/traverse, others nothing |
| `private/` | labadmin | labadmin | `700` | only its owner; even sudo-less admins are locked out |
| `public/` | root | root | `755` | reads for all, writes for root only |
| `public/readme.txt` | root | root | `644` | readable, not writable |

## 7. Problems hit and fixes

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | First SSH attempt: `Connection refused` on 2201 | host had rebooted overnight; hard shutdown left both VMs `aborted` and `vboxnet0` `Down` | restarted both, then enabled autostart via user systemd unit + linger (see ISSUES #9 and scripts/README.md) |
| 2 | `setfacl` unavailable | `acl` package not part of the minimal server seed | installed `acl` (39 kB) before running the setup |

Recorded in `ISSUES.md` (#9).

## 8. What I learned

Unix permissions answer three different questions — *who owns it*, *what group is it*, and *what may
everyone else do* — and the trick to a real shared folder is the **setgid bit**: it makes new files
inherit the team group instead of the creator's private group, which is why alice's file was
immediately usable by carol and readable by bob. The second lesson is that `chmod` is a three-slot
tool and cannot express "two groups with different rights"; that needs ACLs, and mixing the two is
normal in practice (`2770` for the owning team plus one ACL for the read-only team). Finally,
permissions are only proven by trying to break them: verifying that bob **can** read but **cannot**
delete, and that alice **cannot** even list `private`, is far more convincing than reading the
`ls -l` output — the negative tests are the ones that catch a mis-set bit.
