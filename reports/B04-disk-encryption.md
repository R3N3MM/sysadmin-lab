# B04 — Encrypt a virtual disk and protect files

**Date:** 2026-11-30 · **VM:** `Storage Server` (guest `storage-server`, 192.168.56.12)
**Snapshots:** `B04-pre`, `B04-done`, `B04-fix-done` (Storage); `B04-pre`, `B04-done` (NC)

---

## 1. Objective

From the README:

> Take a VM snapshot and a separate backup first. Choose an encryption method supported by the VM
> and course requirements. Follow the tool's documented procedure. Store recovery keys securely and
> separately from the encrypted data. Test access after a controlled shutdown and restart.

## 2. Design decision

| Choice | Value | Why |
|---|---|---|
| Where | New dedicated 2 GiB VDI on `Storage Server` | The brief says never experiment on the only copy of important data; a separate disk leaves the OS and NFS data untouched |
| Format | LUKS2 | Current standard; Argon2id KDF; header backup/restore supported |
| Cipher | `aes-xts-plain64`, 512-bit key | AES-XTS is the recommended disk-encryption mode; 512-bit XTS = two 256-bit keys |
| KDF | Argon2id (cryptsetup default) | Memory-hard, resists GPU/ASIC guessing |
| Filesystem | ext4, label `labsecure`, mounted at `/mnt/secure` | Simple, native |
| Unlock | Manual, on demand | The VM boots headless with no console; an automatic prompt would hang boot. The disk stays locked until an admin unlocks it |
| Keys | Passphrase + independent recovery key, both off-VM | Passphrase for daily use; recovery key for a lost/forgotten passphrase |

A 2 GiB disk is enough to prove the procedure without competing with the 20 GiB system disk.

## 3. Prerequisites: snapshot + separate backup

Before touching any disk:

```bash
scripts/lab.sh snap nc      B04-pre "before disk encryption lab"
scripts/lab.sh snap storage B04-pre "before disk encryption lab"
scripts/lab.sh sudo storage 'systemctl start lab-backup.service'
scripts/10-pull-backup.sh storage          # separate host copy
```

- `B04-pre` exists on both VMs.
- A fresh storage archive was created and pulled to the host (`backups/storage/`), independent of the
  VM snapshot.

## 4. Build

The storage VM already had one SATA disk; port 1 was free.

```bash
VDI="$HOME/VirtualBox VMs/Ubuntu Server/Storage Server/encrypted-disk.vdi"
VBoxManage createmedium disk --filename "$VDI" --size 2048 --variant Standard
VBoxManage controlvm "Storage Server" acpipowerbutton     # attach needs poweroff
VBoxManage storageattach "Storage Server" --storagectl SATA --port 1 --device 0 \
  --type hdd --medium "$VDI"
VBoxManage startvm "Storage Server" --type headless
```

In the guest the new disk appeared as `/dev/sdb`, 2 GiB, serial `VBfae7565d-794189bd` (matches the
VDI). It was formatted only after a size guard:

```bash
SIZE=$(blockdev --getsize64 /dev/sdb)
[ "$SIZE" = 2147483648 ] || exit 1

cryptsetup luksFormat --batch-mode --type luks2 \
  --cipher aes-xts-plain64 --key-size 512 --hash sha256 --pbkdf argon2id \
  --key-file /tmp/luks-pw /dev/sdb

cryptsetup luksAddKey --key-file /tmp/luks-pw /dev/sdb /tmp/recovery.key
cryptsetup open --key-file /tmp/luks-pw /dev/sdb labcrypt
mkfs.ext4 -q -L labsecure /dev/mapper/labcrypt
mount /dev/mapper/labcrypt /mnt/secure
```

The passphrase and recovery key were copied to the VM only for these commands and then shredded
(`shred -u`). No key remains on the VM.

### Protected file

`/mnt/secure/secret.txt`:

```
LAB-SECRET-MARKER
owner: labadmin
purpose: B04 LUKS disk test
created: 2026-11-30T04:17:14+00:00
```

SHA-256 `8a86a0d6c12e28dc3096cfe904e75299222c40a9d9be29188c5d92dc08c4331e`.

**Plaintext-on-disk check:** reading 256 MiB of the raw device and searching for the marker returned
**0** matches — the file is not present in cleartext.

## 5. Key handling (secure and separate)

| Secret | Location | Mode | Notes |
|---|---|---|---|
| Passphrase | `secrets.env` → `LUKS_PASSPHRASE` | 600 | generated with `openssl rand -base64 32`; gitignored |
| Recovery key | `secrets/luks-recovery.key` | 600 | 64 random bytes; a separate LUKS keyslot |
| LUKS header backup | `secrets/luks-header.img` | 600 | 16 MiB; restores the keyslots if the header is damaged |
| Procedure | `secrets/RECOVERY-README.md` | 600 | discovery, unlock, header restore, key rotation, off-host checklist |

All four are under `secrets/` (or matched by `*.env`), which `.gitignore` excludes. `git check-ignore`
confirms each one.

Header backup checksum (not secret):

```
sha256  c978a2bc9a79f0697729c48292727a04e19cbdccd2e330d980351d31bb065b30
size    16777216 bytes
```

The recovery key and header backup are **not** stored on the VM. The private checklist requires
copying both to an off-host password manager/encrypted USB and verifying the copies.

## 6. Controlled shutdown / restart test

The disk was locked (`umount`, `cryptsetup close`), then the VM was rebooted:

```bash
systemctl reboot
```

After it came back:

| Test | Result |
|---|---|
| `cryptsetup status labcrypt` | `is inactive` |
| `mount /dev/sdb /mnt/secure` | rejected: `unknown filesystem type 'crypto_LUKS'` |
| `/mnt/secure` | not mounted |
| wrong key (64 zero bytes) | rejected: `No key available with this passphrase` |
| unlock with **recovery key** | success; file SHA-256 matched |
| unlock with **passphrase** | success; file SHA-256 matched |
| keys on VM after tests | none (`shred -u`) |

Both unlock paths restored the exact file. The disk was left locked.

> Note: the first attempt at the locked-state checks ran as `labadmin` and produced permission errors
> (`must be superuser`, `Cannot initialize device-mapper`). Those are not encryption results; the
> tests were re-run as root (see B04-WARNINGS #2).

## 7. Management helper

`scripts/04-secure-disk.sh` wraps the safe operations:

```bash
./scripts/04-secure-disk.sh status           # device, mapper, mount
./scripts/04-secure-disk.sh unlock           # passphrase from secrets.env
./scripts/04-secure-disk.sh unlock-recovery  # recovery key from secrets/
./scripts/04-secure-disk.sh lock             # umount + close
```

Safety properties:

- Finds the disk by `TYPE=crypto_LUKS` and requires exactly 2 GiB — never assumes `/dev/sdb`.
- Copies the key to the VM only for the `cryptsetup open` call.
- A remote `trap` shreds the staged key on success or failure.
- The passphrase is read from a 600 temp file, never placed on a command line or printed.
- After mount, the volume root is `700` and owned like `secret.txt`, so the owner can read the file
  while other users cannot traverse the mount.

All four commands were exercised; the disk was left locked.

## 8. End-state verification

```
LUKS:        /dev/sdb, LUKS2, aes-xts-plain64, 512-bit, argon2id
UUID:        2579c6b8-a7e7-46b4-8fed-d9f369df079b
mapper:      labcrypt (inactive)
mount:       /mnt/secure (not mounted)
keys on VM:  none
NFS:         /mnt/labshare mounted on NC Server, share readable
Nextcloud:   installed=true maintenance=false version=35.0.3
site / app:  200 / 200
failed units: 0
snapshots:   Storage B04-pre -> B04-done -> B04-fix-done; NC B04-pre -> B04-done
```

## 9. What I learned

The hardest part was not the cryptography; it was the operational edges. VirtualBox refuses to
attach a disk while the VM is merely saved, so a real power-off is required. The disk must be
identified by content (LUKS type + size) rather than by a name like `/dev/sdb`, because the name is
not stable. And a recovery key is only a recovery key if a copy exists somewhere other than the
machine it protects — which is why the off-host checklist is part of the deliverable, not an
afterthought.
