#!/usr/bin/env bash
# B04 — manage the LUKS2 disk attached to "Storage Server".
#
#   ./scripts/04-secure-disk.sh status
#   ./scripts/04-secure-disk.sh unlock            # passphrase from secrets.env
#   ./scripts/04-secure-disk.sh unlock-recovery   # recovery key from secrets/
#   ./scripts/04-secure-disk.sh lock
#
# Safety:
#   - the disk is found by TYPE=crypto_LUKS and must be exactly 2 GiB
#   - the passphrase/key is copied to the VM only for the cryptsetup call and
#     is shredded by a trap, even on failure
#   - the passphrase is never placed on a command line or printed
set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VM="${VM:-storage}"
MAPPER="labcrypt"
MOUNT="/mnt/secure"
EXPECTED_BYTES=2147483648
PASS_FILE="$LAB_DIR/secrets.env"
RECOVERY_KEY="$LAB_DIR/secrets/luks-recovery.key"

lab() { "$LAB_DIR/scripts/lab.sh" "$@"; }
die() { echo "error: $*" >&2; exit 1; }

# Runs on the VM as root. $DEV is set only after the identity/size check.
remote_prologue='
DEV=$(blkid -t TYPE=crypto_LUKS -o device | head -1)
[ -n "$DEV" ] || { echo "no LUKS device found" >&2; exit 1; }
SIZE=$(blockdev --getsize64 "$DEV")
[ "$SIZE" = 2147483648 ] || { echo "unexpected LUKS device $DEV ($SIZE bytes)" >&2; exit 1; }
'

case "${1:-}" in
  status)
    lab sudo "$VM" "$remote_prologue"'
echo "device: $DEV"
cryptsetup status labcrypt 2>/dev/null || echo "labcrypt: locked"
findmnt -no SOURCE,TARGET,FSTYPE /mnt/secure 2>/dev/null || echo "/mnt/secure: not mounted"
lsblk -f "$DEV"'
    ;;

  unlock|unlock-recovery)
    if lab sudo "$VM" 'cryptsetup status labcrypt >/dev/null 2>&1'; then
      echo "labcrypt is already unlocked"
      lab sudo "$VM" 'mountpoint -q /mnt/secure || { mkdir -p /mnt/secure; mount /dev/mapper/labcrypt /mnt/secure; }; findmnt -no SOURCE,TARGET /mnt/secure'
      exit 0
    fi

    if [ "$1" = unlock ]; then
      [ -r "$PASS_FILE" ] || die "missing $PASS_FILE"
      tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
      chmod 600 "$tmp"
      grep '^LUKS_PASSPHRASE=' "$PASS_FILE" | cut -d= -f2- | tr -d '\n' > "$tmp"
      [ -s "$tmp" ] || die "LUKS_PASSPHRASE is empty in $PASS_FILE"
      lab scp "$VM" "$tmp" /tmp/.luks-pw
      rm -f "$tmp"; trap - EXIT
      keyarg="/tmp/.luks-pw"
    else
      [ -r "$RECOVERY_KEY" ] || die "missing $RECOVERY_KEY"
      lab scp "$VM" "$RECOVERY_KEY" /tmp/.luks-recovery
      keyarg="/tmp/.luks-recovery"
    fi

    lab sudo "$VM" "$remote_prologue""
set -e
trap 'shred -u $keyarg 2>/dev/null || rm -f $keyarg' EXIT
chmod 600 $keyarg
cryptsetup open --key-file $keyarg \"\$DEV\" $MAPPER
mkdir -p $MOUNT
mount /dev/mapper/$MAPPER $MOUNT
# Keep the volume private, but let the owner of the protected file reach it.
# (Root-only would make a labadmin-owned file unreadable by labadmin.)
chmod 700 $MOUNT
[ -e $MOUNT/secret.txt ] && chown --reference=$MOUNT/secret.txt $MOUNT || true
cryptsetup status $MAPPER | sed -n '1,6p'
findmnt -no SOURCE,TARGET,FSTYPE $MOUNT"
    ;;

  lock)
    lab sudo "$VM" '
umount /mnt/secure 2>/dev/null || true
cryptsetup close labcrypt 2>/dev/null || true
cryptsetup status labcrypt 2>&1 || echo "labcrypt: locked"
findmnt /mnt/secure || echo "/mnt/secure: not mounted"'
    ;;

  *)
    echo "usage: $0 status|unlock|unlock-recovery|lock" >&2
    exit 2 ;;
esac
