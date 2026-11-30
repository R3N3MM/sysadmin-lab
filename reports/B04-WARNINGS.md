# B04 — potential issues and fixes

**Date:** 2026-11-30 · **Scope:** issues found while building and testing B04
**Snapshots:** `B04-done` (both VMs), `B04-fix-done` (Storage Server)

---

## 1. Why this pass

B04 worked end to end, but the build and the tests exposed a set of operational edges: some were
fixed in place, some are deliberate design choices, and one is an action only the owner can complete
(off-host key copies). This pass records all of them so nothing is silently left open.

## 2. Fixed

| # | Issue | Fix | Verification |
|---|---|---|---|
| 1 | `VBoxManage storageattach` failed with `The machine is not mutable or running (state is Saved)` | A saved VM is not mutable. The VM is now cleanly ACPI-powered-off before attaching, then started again | `storageattach` succeeded; guest saw `/dev/sdb` 2 GiB with the matching serial |
| 2 | Locked-state tests run as `labadmin` reported `must be superuser` / `Cannot initialize device-mapper` — false negatives, not encryption results | Re-ran the mount/wrong-key/status checks as root | `cryptsetup status` = inactive; plain mount rejected as `crypto_LUKS`; wrong key rejected |
| 3 | The raw-plaintext check failed with `strings: command not found`, so the marker scan silently did nothing | Used `dd ... \| grep -a -c` instead of `strings` | 0 marker matches across 256 MiB of the raw device |
| 4 | The build assumed the new disk would be `/dev/sdb`; device names are not stable | `scripts/04-secure-disk.sh` discovers the disk by `blkid -t TYPE=crypto_LUKS`, requires exactly 2 GiB, and reports the UUID before acting | `status`, `unlock`, `unlock-recovery`, `lock` all resolved `/dev/sdb` by content, not by name |
| 5 | The passphrase and recovery key were briefly copied to the VM for formatting | Keys are shredded immediately after use; the helper copies a key only for the `cryptsetup open` call and a remote `trap` shreds it on success or failure; the passphrase is never on a command line or printed | `ls /tmp/.luks-pw /tmp/.luks-recovery` = none; both unlock tests left no key behind |
| 6 | The helper mounted `/mnt/secure` as `root:root 700`, so the `labadmin`-owned `secret.txt` was unreadable by its owner | After mount, the volume root is `700` and `chown`ed to the owner of `secret.txt` (`chown --reference`) | As `labadmin` (no sudo): `ls -ld` = `labadmin labadmin`, SHA-256 and contents read correctly. Captured in `B04-fix-done` |

## 3. Accepted by design (documented, not changed)

| # | Item | Why |
|---|---|---|
| 7 | The encrypted disk does **not** unlock automatically at boot | The VM is headless with no console; an interactive LUKS prompt would hang boot. Manual unlock is the intended model, and the recovery key covers a lost passphrase. Documented in `secrets/RECOVERY-README.md` |
| 8 | A **running** VM snapshot captures RAM, which would contain the volume key while unlocked | Policy: lock the disk before any snapshot. `B04-done` and `B04-fix-done` were taken cold (powered off), not live |
| 9 | A LUKS header backup becomes stale after a key rotation | The recovery checklist includes the refresh procedure: rotate → test → `luksHeaderBackup` → new checksum → replace off-host copies |
| 10 | The header backup contains the keyslots and is therefore sensitive | Stored at `secrets/luks-header.img`, mode 600, gitignored; treated like the recovery key |
| 11 | The passphrase is stored in plaintext in `secrets.env` | Accepted for this single-user lab: mode 600 and gitignored. The checklist also stores it in a password manager, which is the durable copy |

## 4. Open action (owner)

| # | Action | Why it matters |
|---|---|---|
| 12 | Copy `secrets/luks-recovery.key` and `secrets/luks-header.img` to an off-host password manager / encrypted USB, and store the passphrase in a separate password-manager entry | A recovery key stored only on the protected host is not a recovery key. The checklist in `secrets/RECOVERY-README.md` has the steps and the checksums to verify the copies |

This cannot be automated safely from here: writing a secret to an external account or removable
medium requires the owner's device and consent.

## 5. End-state verification

```
disk:        /dev/sdb LUKS2, aes-xts-plain64 512-bit, argon2id, UUID 2579c6b8-...
mapper:      labcrypt inactive
mount:       /mnt/secure not mounted
keys on VM:  none
owner read:  labadmin can read secret.txt (sha256 8a86a0d6...)
NFS:         mounted, share readable
Nextcloud:   installed=true maintenance=false
site / app:  200 / 200
failed units: 0
snapshots:   Storage B04-pre -> B04-done -> B04-fix-done
             NC      B04-pre -> B04-done
```

## 6. What I learned

Most of the risk in disk encryption is around the disk, not inside it: when VirtualBox will let you
attach it, whether a test actually ran as root, whether a key was left in `/tmp`, and whether the
recovery copy exists off the host. The cryptography (LUKS2/AES-XTS/Argon2id) is the easy part; the
operational discipline is what makes the protection real.
