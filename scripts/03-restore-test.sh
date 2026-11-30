#!/usr/bin/env bash
# B3 — restore a lab archive into a SEPARATE directory and a SCRATCH database,
# then compare the result with the live system. Runs on nc-server as root.
#
# Usage: 03-restore-test.sh /var/backups/lab/lab-YYYYmmdd-HHMMSS.tar.gz
#        CLEANUP=1 03-restore-test.sh ...   # drop scratch DB + dirs on success
#
# It does NOT touch live paths, the live database, or the live volume:
#   system files -> /var/tmp/restore-test
#   Nextcloud DB -> scratch database `nextcloud_restore`
#   volume files -> /var/tmp/restore-test/nextcloud/volume
#
# Exit: 0 all comparisons match, 1 any mismatch or failure.

set -euo pipefail

ARCHIVE="${1:?usage: $0 /var/backups/lab/lab-*.tar.gz}"
DEST="${DEST:-/var/tmp/restore-test}"
LIVE_VOL="${LIVE_VOL:-/var/tmp/live-nc}"
NC_DIR="${NC_DIR:-/home/labadmin/nextcloud}"
SCRATCH_DB="nextcloud_restore"
RC=0

log() { printf '%s %s\n' "$(date -Is)" "$*"; }
nc()  { docker compose --project-directory "$NC_DIR" "$@"; }
dbq() { local db="$1" sql="$2"
        nc exec -T db sh -c "exec mariadb -N -B -u root -p\"\$MARIADB_ROOT_PASSWORD\" '$db' -e \"$sql\""; }

check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then
    printf 'MATCH   %-34s %s\n' "$1" "$3"
  else
    printf 'MISMATCH %-33s expected=%s actual=%s\n' "$1" "$2" "$3"
    RC=1
  fi
}

[ -f "$ARCHIVE" ] || { echo "no such archive: $ARCHIVE" >&2; exit 1; }

# ---------- 1. extract ----------
rm -rf -- "$DEST"
mkdir -p "$DEST"
log "extracting $ARCHIVE -> $DEST"
t0=$(date +%s)
tar -xzf "$ARCHIVE" -C "$DEST"
t1=$(date +%s)
log "extract took $((t1 - t0))s"

# ---------- 2. system files: byte-for-byte diff ----------
log "comparing restored system files with live paths"
for p in var/www/labsite etc/nginx/sites-available etc/ssh/sshd_config.d \
         home/labadmin/docker-labsite; do
  if diff -r "$DEST/$p" "/$p" >/dev/null 2>&1; then
    printf 'MATCH   %-34s (diff -r)\n' "$p"
  else
    printf 'MISMATCH %-33s (diff -r)\n' "$p"
    RC=1
  fi
done
for f in etc/nginx/nginx.conf etc/ufw/user.rules; do
  if cmp -s "$DEST/$f" "/$f"; then
    printf 'MATCH   %-34s (cmp)\n' "$f"
  else
    printf 'MISMATCH %-33s (cmp)\n' "$f"
    RC=1
  fi
done

# ---------- 3. database: restore into a scratch schema, compare ----------
log "creating scratch database $SCRATCH_DB"
nc exec -T db sh -c \
  "exec mariadb -u root -p\"\$MARIADB_ROOT_PASSWORD\" -e \"DROP DATABASE IF EXISTS $SCRATCH_DB; CREATE DATABASE $SCRATCH_DB\"" >/dev/null

log "loading the dump into $SCRATCH_DB"
t0=$(date +%s)
zcat "$DEST/nextcloud/db.sql.gz" | nc exec -T db sh -c \
  "exec mariadb -u root -p\"\$MARIADB_ROOT_PASSWORD\" $SCRATCH_DB"
t1=$(date +%s)
log "database restore took $((t1 - t0))s"

check "tables" \
  "$(dbq nextcloud 'SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=DATABASE()')" \
  "$(dbq "$SCRATCH_DB" 'SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=DATABASE()')"
for t in oc_users oc_accounts oc_filecache oc_storages oc_mounts; do
  check "rows in $t" \
    "$(dbq nextcloud "SELECT COUNT(*) FROM $t")" \
    "$(dbq "$SCRATCH_DB" "SELECT COUNT(*) FROM $t")"
done
check "admin account present" \
  "$(dbq nextcloud "SELECT COUNT(*) FROM oc_users WHERE uid='labadmin'")" \
  "$(dbq "$SCRATCH_DB" "SELECT COUNT(*) FROM oc_users WHERE uid='labadmin'")"

# ---------- 4. volume: compare restored files with a fresh read ----------
log "reading the live volume for comparison"
rm -rf -- "$LIVE_VOL"
mkdir -p "$LIVE_VOL"
docker run --rm --entrypoint tar -v nextcloud_nc_data:/data:ro nextcloud:apache \
  -C /data -cf - config data custom_apps themes | tar -C "$LIVE_VOL" -xf -

# nextcloud.log is appended by every request, so it always differs from the
# archived copy; it is runtime log data, not user data.
if diff -r -x nextcloud.log "$DEST/nextcloud/volume" "$LIVE_VOL" >/dev/null 2>&1; then
  printf 'MATCH   %-34s (diff -r, log excluded)\n' "nextcloud volume"
else
  printf 'MISMATCH %-34s (diff -r, log excluded)\n' "nextcloud volume"
  RC=1
fi
log "restored files=$(find "$DEST/nextcloud/volume" -type f | wc -l) live files=$(find "$LIVE_VOL" -type f | wc -l)"

# ---------- 5. metadata manifest for the cross-VM comparison ----------
( cd "$DEST" && find . -type f -printf '%P %m %u %g %s\n' | sort ) > /var/tmp/restore-meta.txt
( cd "$DEST" && find . -type f -exec sha256sum {} + | sed 's#  \./#  #' | sort ) > /var/tmp/restore-sha256.txt
log "manifests written: /var/tmp/restore-meta.txt /var/tmp/restore-sha256.txt"

if [ "$RC" -eq 0 ]; then
  log "RESTORE TEST PASSED"
  if [ "${CLEANUP:-0}" = 1 ]; then
    log "removing scratch database and directories"
    nc exec -T db sh -c \
      "exec mariadb -u root -p\"\$MARIADB_ROOT_PASSWORD\" -e \"DROP DATABASE IF EXISTS $SCRATCH_DB\"" >/dev/null || true
    rm -rf -- "$DEST" "$LIVE_VOL" /var/tmp/restore-meta.txt /var/tmp/restore-sha256.txt
    log "scratch artifacts removed"
  fi
else
  log "RESTORE TEST FAILED (scratch artifacts kept for diagnosis)"
fi
exit "$RC"
