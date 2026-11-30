#!/usr/bin/env bash
# B3 — nightly lab backup for storage-server. Installed as /usr/local/sbin/lab-backup.sh
#
# Archives what cannot be rebuilt on this VM:
#   srv/labshare                 shared data (NFS export)
#   etc/exports.d                NFS export definitions
#   etc/ufw/user.rules           firewall rules
#   etc/ssh/sshd_config.d        SSH drop-ins (if any)
#   etc/fstab                    mount configuration
#
# Consistency: /srv/labshare is a live NFS export, so it is NOT tarred in place.
# It is first copied with rsync into a staging directory; rsync is repeated until
# a pass reports no changes (max 3). The archive is then built from that static
# copy, so a write during the backup cannot tear a file inside the archive.
# If the share never stabilises, the run fails instead of shipping a bad copy.
#
# Paths are stored relative to / so a restore needs no -P:
#   tar -xzf lab-YYYYmmdd-HHMMSS.tar.gz -C /tmp/restore-root
#
# Exit codes: 0 ok, 1 a source disappeared, 2 archive/integrity failure.

set -euo pipefail
umask 077

DEST="${DEST:-/var/backups/lab}"
KEEP="${KEEP:-7}"
STAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE="$DEST/lab-$STAMP.tar.gz"
n=1
while [ -e "$ARCHIVE" ]; do
  ARCHIVE="$DEST/lab-$STAMP-$n.tar.gz"
  n=$((n + 1))
done

SOURCES=(
  srv/labshare
  etc/exports.d
  etc/ufw/user.rules
  etc/ssh/sshd_config.d
  etc/fstab
)

log() { printf '%s %s\n' "$(date -Is)" "$*"; }
die() { log "ERROR $*"; exit "${2:-1}"; }

# One backup at a time; a second invocation exits quietly.
exec 9>/run/lab-backup.lock
flock -n 9 || { log "another backup is already running"; exit 0; }

install -d -m 700 "$DEST"
STAGE="$(mktemp -d /var/tmp/lab-backup.XXXXXX)"
trap 'rm -rf -- "$STAGE"' EXIT

for p in "${SOURCES[@]}"; do
  [ -e "/$p" ] || die "missing source: /$p" 1
done

# ---------- stage a stable copy of the live share ----------
mkdir -p "$STAGE/srv"
changes=-1
for pass in 1 2 3; do
  changes=$(rsync -aHAX --delete --itemize-changes \
              /srv/labshare/ "$STAGE/srv/labshare/" | wc -l)
  log "rsync pass $pass: $changes change(s)"
  [ "$changes" -eq 0 ] && break
done
[ "$changes" -eq 0 ] || die "share kept changing during backup; refusing an inconsistent archive" 2

staged_files=$(find "$STAGE/srv/labshare" -type f | wc -l)
log "staged $staged_files file(s) from /srv/labshare"

# ---------- build the archive from the staged copy + config ----------
tmp="$ARCHIVE.tmp"
TAR_ARGS=(-czf "$tmp" -C "$STAGE" srv)
for p in etc/exports.d etc/ufw/user.rules etc/ssh/sshd_config.d etc/fstab; do
  TAR_ARGS+=(-C / "$p")
done
tar "${TAR_ARGS[@]}" || die "tar failed" 2
tar -tzf "$tmp" >/dev/null || die "archive is not readable" 2

mv "$tmp" "$ARCHIVE"
( cd "$DEST" && sha256sum "$(basename "$ARCHIVE")" > "$(basename "$ARCHIVE").sha256" ) \
  || die "checksum failed" 2

size=$(du -h "$ARCHIVE" | cut -f1)
files=$(tar -tzf "$ARCHIVE" | wc -l)
log "OK $ARCHIVE size=$size files=$files staged_files=$staged_files"

ls -1t "$DEST"/lab-*.tar.gz 2>/dev/null | tail -n +$((KEEP + 1)) | while read -r old; do
  log "prune $old"
  rm -f -- "$old" "$old.sha256"
done

log "done"
