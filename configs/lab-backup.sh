#!/usr/bin/env bash
# B3 — nightly lab backup for nc-server. Installed as /usr/local/sbin/lab-backup.sh
#
# One archive per run, containing everything that is NOT reproducible:
#   var/www/labsite              static site
#   etc/nginx                    nginx.conf + sites-available
#   etc/ssh/sshd_config.d        SSH hardening drop-ins
#   etc/ufw/user.rules           firewall rules
#   home/labadmin/docker-labsite container build context
#   nextcloud/db.sql.gz          consistent MariaDB dump (all schemas of `nextcloud`)
#   nextcloud/volume/            config/ data/ custom_apps/ themes/ from nc_data
#   manifest.txt                 time, host, Nextcloud version, counts, sizes
#
# Nextcloud consistency: maintenance mode is switched ON around the dump and the
# volume read, and is switched OFF by an EXIT trap even if the run fails.
#
# Paths are stored relative to / (plus the nextcloud/ staging prefix), so a
# restore needs no -P:
#   tar -xzf lab-YYYYmmdd-HHMMSS.tar.gz -C /tmp/restore-root
#
# Exit codes: 0 ok, 1 a source disappeared, 2 archive/integrity failure,
#             3 Nextcloud stack unavailable while NEXTCLOUD_REQUIRED=1.

set -euo pipefail
umask 077

DEST="${DEST:-/var/backups/lab}"
KEEP="${KEEP:-7}"
NC_DIR="${NC_DIR:-/home/labadmin/nextcloud}"
NEXTCLOUD_REQUIRED="${NEXTCLOUD_REQUIRED:-1}"
# A transient Docker failure (e.g. the daemon restarting after a clock jump)
# must not lose a whole night's backup, so the Nextcloud steps are retried a
# bounded number of times.
RETRY_TRIES="${RETRY_TRIES:-3}"
RETRY_DELAY="${RETRY_DELAY:-5}"
STAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE="$DEST/lab-$STAMP.tar.gz"
# Two runs inside the same second must not overwrite each other.
n=1
while [ -e "$ARCHIVE" ]; do
  ARCHIVE="$DEST/lab-$STAMP-$n.tar.gz"
  n=$((n + 1))
done

SYSTEM_SOURCES=(
  var/www/labsite
  etc/nginx/nginx.conf
  etc/nginx/sites-available
  etc/ssh/sshd_config.d
  etc/ufw/user.rules
  home/labadmin/docker-labsite
)

log() { printf '%s %s\n' "$(date -Is)" "$*"; }
die() { log "ERROR $*"; exit "${2:-1}"; }

# One backup at a time; a second invocation exits quietly.
exec 9>/run/lab-backup.lock
flock -n 9 || { log "another backup is already running"; exit 0; }

install -d -m 700 "$DEST"
STAGE="$(mktemp -d /var/tmp/lab-backup.XXXXXX)"
NC_MAINT=0

nc() { docker compose --project-directory "$NC_DIR" "$@"; }

# Run a command, retrying on failure. Only use it for idempotent steps: the
# extraction helpers below clear their destination first so a retry cannot
# leave a half-written file behind.
retry() {
  local _rt_tries="$RETRY_TRIES" _rt_delay="$RETRY_DELAY" _rt_n=1 _rt_rc
  while :; do
    _rt_rc=0
    "$@" || _rt_rc=$?
    [ "$_rt_rc" -eq 0 ] && return 0
    if [ "$_rt_n" -ge "$_rt_tries" ]; then
      log "ERROR: $1 failed after $_rt_n attempt(s) (rc=$_rt_rc)"
      return "$_rt_rc"
    fi
    log "WARN: $1 failed (rc=$_rt_rc), retrying in ${_rt_delay}s (attempt $_rt_n/$_rt_tries)"
    sleep "$_rt_delay"
    _rt_n=$((_rt_n + 1))
  done
}

# --- Nextcloud steps (each is idempotent so `retry` can re-run it) ---------
dump_nc_db() {
  nc exec -T db sh -c \
    'exec mariadb-dump --single-transaction --quick --routines --triggers -u root -p"$MARIADB_ROOT_PASSWORD" nextcloud' \
    | gzip > "$STAGE/nextcloud/db.sql.gz"
}

read_nc_volume() {
  rm -rf -- "$STAGE/nextcloud/volume"
  mkdir -p "$STAGE/nextcloud/volume"
  docker run --rm --entrypoint tar -v nextcloud_nc_data:/data:ro nextcloud:apache \
    -C /data -cf - config data custom_apps themes \
    | tar -C "$STAGE/nextcloud/volume" -xf -
}

refresh_nc_config() {
  rm -f -- "$STAGE/nextcloud/volume/config/config.php"
  docker run --rm --entrypoint tar -v nextcloud_nc_data:/data:ro nextcloud:apache \
    -C /data -cf - config/config.php \
    | tar -C "$STAGE/nextcloud/volume" -xf -
}

cleanup() {
  local rc=$?
  trap - EXIT
  if [ "$NC_MAINT" = 1 ]; then
    log "disabling Nextcloud maintenance mode"
    nc exec -T -u www-data app php occ maintenance:mode --off >/dev/null 2>&1 \
      || log "WARN: could not disable maintenance mode — check manually"
  fi
  rm -rf -- "$STAGE"
  exit "$rc"
}
trap cleanup EXIT

# A backup that silently skips a missing path is worse than no backup.
for p in "${SYSTEM_SOURCES[@]}"; do
  [ -e "/$p" ] || die "missing source: /$p" 1
done

# ---------- Nextcloud: consistent DB + non-reproducible data ----------
# NEXTCLOUD_REQUIRED=1 (default): include Nextcloud and fail if it is missing.
# NEXTCLOUD_REQUIRED=0: skip Nextcloud entirely (used only for tests/diagnostics).
if [ "$NEXTCLOUD_REQUIRED" = 1 ]; then
  [ -f "$NC_DIR/compose.yaml" ] || die "missing $NC_DIR/compose.yaml" 1
  [ -n "$(nc ps -q app 2>/dev/null || true)" ] \
    || die "Nextcloud app container is not running (NEXTCLOUD_REQUIRED=$NEXTCLOUD_REQUIRED)" 3

  mkdir -p "$STAGE/nextcloud/volume"
  log "enabling Nextcloud maintenance mode"
  nc exec -T -u www-data app php occ maintenance:mode --on >/dev/null
  NC_MAINT=1

  log "dumping Nextcloud database"
  retry dump_nc_db || die "database dump failed" 2

  log "reading Nextcloud data volume (config data custom_apps themes)"
  retry read_nc_volume || die "volume archive failed" 2

  log "disabling Nextcloud maintenance mode"
  nc exec -T -u www-data app php occ maintenance:mode --off >/dev/null
  NC_MAINT=0

  # `occ maintenance:mode --on` writes 'maintenance' => true into config.php,
  # so the volume read above captured maintenance mode. Refresh that one file
  # from the now-normal live volume; otherwise a restore boots in maintenance.
  log "refreshing config/config.php after maintenance mode"
  retry refresh_nc_config || die "could not refresh config/config.php" 2

  gzip -t "$STAGE/nextcloud/db.sql.gz" || die "database dump is not valid gzip" 2
  tables="$(zcat "$STAGE/nextcloud/db.sql.gz" | grep -c '^CREATE TABLE' || true)"
  [ "${tables:-0}" -gt 0 ] || die "database dump contains no tables" 2
  data_files="$(find "$STAGE/nextcloud/volume" -type f | wc -l)"
  [ "$data_files" -gt 0 ] || die "Nextcloud data archive is empty" 2
  nc_version="$(nc exec -T -u www-data app php occ status 2>/dev/null \
    | awk -F': ' '/versionstring/{print $2; exit}')"
  db_bytes="$(du -sh "$STAGE/nextcloud/db.sql.gz" | cut -f1)"
  data_bytes="$(du -sh "$STAGE/nextcloud/volume" | cut -f1)"
else
  log "WARN: NEXTCLOUD_REQUIRED=0 — archive will NOT contain Nextcloud"
  tables=0; data_files=0; nc_version="skipped"; db_bytes=0; data_bytes=0
fi

{
  printf 'created=%s\n' "$(date -Is)"
  printf 'host=%s\n' "$(hostname)"
  printf 'nextcloud_version=%s\n' "$nc_version"
  printf 'nextcloud_db_tables=%s\n' "$tables"
  printf 'nextcloud_data_files=%s\n' "$data_files"
  printf 'nextcloud_db_size=%s\n' "$db_bytes"
  printf 'nextcloud_data_size=%s\n' "$data_bytes"
  printf 'system_sources=%s\n' "${SYSTEM_SOURCES[*]}"
} > "$STAGE/manifest.txt"

# ---------- build one archive ----------
tmp="$ARCHIVE.tmp"
log "creating archive"
TAR_ARGS=(-czf "$tmp" -C / "${SYSTEM_SOURCES[@]}")
if [ "$NEXTCLOUD_REQUIRED" = 1 ]; then
  TAR_ARGS+=(-C "$STAGE" nextcloud)
fi
TAR_ARGS+=(-C "$STAGE" manifest.txt)
tar "${TAR_ARGS[@]}" || die "tar failed" 2

# Integrity: the archive must be readable and complete before it replaces
# anything, and a checksum must exist for the copy that leaves the VM.
tar -tzf "$tmp" >/dev/null || die "archive is not readable" 2
mv "$tmp" "$ARCHIVE"
( cd "$DEST" && sha256sum "$(basename "$ARCHIVE")" > "$(basename "$ARCHIVE").sha256" ) \
  || die "checksum failed" 2

size=$(du -h "$ARCHIVE" | cut -f1)
files=$(tar -tzf "$ARCHIVE" | wc -l)
log "OK $ARCHIVE size=$size files=$files nextcloud=$nc_version tables=$tables data_files=$data_files"

# Retention: keep the newest $KEEP archives, delete the rest (and sidecars).
ls -1t "$DEST"/lab-*.tar.gz 2>/dev/null | tail -n +$((KEEP + 1)) | while read -r old; do
  log "prune $old"
  rm -f -- "$old" "$old.sha256"
done

log "done"
