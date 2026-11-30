#!/usr/bin/env bash
# B3 — pull the newest lab archive from each VM to the host (off-box copy).
# Each VM keeps 7 daily archives; the host keeps the 3 newest per VM.
#
# The remote checksum is read first. If the host already holds that exact
# archive, the 121 MB download is skipped, so this is safe to run hourly.
#
# Usage: ./scripts/10-pull-backup.sh [vm ...]     (default: nc storage)
set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEEP=3

if [ "$#" -gt 0 ]; then
  VMS=("$@")
else
  VMS=(nc storage)
fi

prune() { # prune <dest>
  ls -1t "$1"/lab-*.tar.gz 2>/dev/null | tail -n +$((KEEP + 1)) | while read -r old; do
    echo "[$VM] prune host copy $(basename "$old")"
    rm -f -- "$old" "$old.sha256"
  done
}

for VM in "${VMS[@]}"; do
  DEST="$LAB_DIR/backups/$VM"
  mkdir -p "$DEST"
  chmod 700 "$DEST"

  LATEST="$("$LAB_DIR/scripts/lab.sh" sudo "$VM" 'ls -1t /var/backups/lab/lab-*.tar.gz | head -1')"
  [ -n "$LATEST" ] || { echo "no archive found on $VM"; exit 1; }
  NAME="$(basename "$LATEST")"

  REMOTE_SUM="$("$LAB_DIR/scripts/lab.sh" sudo "$VM" "sha256sum $LATEST" | awk '{print $1}')"

  if [ -f "$DEST/$NAME" ] && [ "$(sha256sum "$DEST/$NAME" | awk '{print $1}')" = "$REMOTE_SUM" ]; then
    printf '%s  %s\n' "$REMOTE_SUM" "$NAME" > "$DEST/$NAME.sha256"
    echo "[$VM] up to date: $NAME"
    prune "$DEST"
    continue
  fi

  echo "[$VM] pulling $NAME"
  "$LAB_DIR/scripts/lab.sh" sudo "$VM" "cat $LATEST" > "$DEST/$NAME.part"
  mv "$DEST/$NAME.part" "$DEST/$NAME"

  LOCAL_SUM="$(sha256sum "$DEST/$NAME" | awk '{print $1}')"
  if [ "$REMOTE_SUM" != "$LOCAL_SUM" ]; then
    echo "[$VM] CHECKSUM MISMATCH: remote=$REMOTE_SUM local=$LOCAL_SUM" >&2
    exit 2
  fi

  printf '%s  %s\n' "$LOCAL_SUM" "$NAME" > "$DEST/$NAME.sha256"
  tar -tzf "$DEST/$NAME" >/dev/null

  prune "$DEST"

  echo "[$VM] ok: $NAME ($(du -h "$DEST/$NAME" | cut -f1), $(tar -tzf "$DEST/$NAME" | wc -l) entries)"
done
