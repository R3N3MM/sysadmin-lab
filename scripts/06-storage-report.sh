#!/usr/bin/env bash
# B06 — storage capacity report for the lab VMs.
#
# Reports capacity, used, available and percentage used for real filesystems
# (local disks and NFS/CIFS mounts), plus inode usage, and exits with a
# monitoring-friendly code. It is strictly read-only: it never deletes,
# truncates or compacts anything.
#
# Thresholds (defaults, overridable by flag or environment):
#   used %      warn >= 80   crit >= 90      WARN_PCT / CRIT_PCT
#   free space  warn <  5 GiB crit <  1 GiB  WARN_FREE_GIB / CRIT_FREE_GIB
#   inodes %    warn >= 85   crit >= 95      WARN_INODE_PCT / CRIT_INODE_PCT
# The worst signal per filesystem wins. The absolute free-space floor is only
# applied to volumes at least 4x the warning floor, so a large volume at 79%
# still trips on a small margin while a small /boot is judged by percentage
# (350 MiB free on a 1 GiB ESP is normal, not critical).
#
# Enumeration uses `findmnt` (reads /proc/self/mountinfo, never statfs), and
# every filesystem is queried separately under `timeout`. One stale NFS mount
# therefore cannot hang or blind the report: it is listed under COULD NOT READ
# while the local disks still report, and the run exits 3.
#
# Exit codes: 0 all OK, 1 warning, 2 critical, 3 incomplete collection
#             (bad arguments, or at least one filesystem/path could not be read).
#
# Usage:
#   ./06-storage-report.sh [options]
#     --warn PCT            used-percentage warning threshold (default 80)
#     --crit PCT            used-percentage critical threshold (default 90)
#     --min-free-warn GIB   warn when available space is below GIB (default 5)
#     --min-free-crit GIB   crit when available space is below GIB (default 1)
#     --inode-warn PCT      inode warning threshold (default 85)
#     --inode-crit PCT      inode critical threshold (default 95)
#     --du PATH             also report `du -sh` for PATH (read-only)
#     --json                machine-readable output (for future monitoring)
#     --quiet               print only non-OK filesystems + summary (cron)
#     -h, --help            this text

set -euo pipefail
export LC_ALL=C

WARN_PCT="${WARN_PCT:-80}"
CRIT_PCT="${CRIT_PCT:-90}"
WARN_FREE_GIB="${WARN_FREE_GIB:-5}"
CRIT_FREE_GIB="${CRIT_FREE_GIB:-1}"
WARN_INODE_PCT="${WARN_INODE_PCT:-85}"
CRIT_INODE_PCT="${CRIT_INODE_PCT:-95}"
DU_PATH=""
JSON=0
QUIET=0
DF_TIMEOUT="${DF_TIMEOUT:-10}"

# Real filesystem types. Everything else (tmpfs, overlay, proc, sysfs, ...) is
# not capacity the lab can run out of, so it is noise. Extend this list if a
# new filesystem is introduced.
FS_TYPES_RE='^(ext[234]|xfs|btrfs|nfs4?|cifs|fuseblk|f2fs|vfat|zfs)$'

die() { printf 'error: %s\n' "$*" >&2; exit "${2:-3}"; }

usage() { sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

is_pct() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -le 100 ]
}

is_num() {
  case "$1" in ''|*[!0-9.]*|*.*.*) return 1 ;; esac
  awk -v v="$1" 'BEGIN { exit !(v >= 0) }'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --warn)            WARN_PCT="${2:-}"; shift 2 ;;
    --crit)            CRIT_PCT="${2:-}"; shift 2 ;;
    --min-free-warn)   WARN_FREE_GIB="${2:-}"; shift 2 ;;
    --min-free-crit)   CRIT_FREE_GIB="${2:-}"; shift 2 ;;
    --inode-warn)      WARN_INODE_PCT="${2:-}"; shift 2 ;;
    --inode-crit)      CRIT_INODE_PCT="${2:-}"; shift 2 ;;
    --du)              DU_PATH="${2:-}"; shift 2 ;;
    --json)            JSON=1; shift ;;
    --quiet)           QUIET=1; shift ;;
    -h|--help)         usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" 3 ;;
  esac
done

# Validate before doing any work: a silently wrong threshold is worse than a
# refused run.
is_pct "$WARN_PCT"       || die "--warn must be an integer 0-100" 3
is_pct "$CRIT_PCT"       || die "--crit must be an integer 0-100" 3
is_pct "$WARN_INODE_PCT" || die "--inode-warn must be an integer 0-100" 3
is_pct "$CRIT_INODE_PCT" || die "--inode-crit must be an integer 0-100" 3
is_num "$WARN_FREE_GIB"  || die "--min-free-warn must be a non-negative number" 3
is_num "$CRIT_FREE_GIB"  || die "--min-free-crit must be a non-negative number" 3
[ "$WARN_PCT" -le "$CRIT_PCT" ] || die "warning threshold must not exceed critical threshold" 3
[ "$WARN_INODE_PCT" -le "$CRIT_INODE_PCT" ] || die "inode warning threshold must not exceed critical" 3
awk -v w="$WARN_FREE_GIB" -v c="$CRIT_FREE_GIB" 'BEGIN { exit !(w >= c) }' \
  || die "free-space warning floor must be >= the critical floor" 3

gib() { awk -v g="$1" 'BEGIN { printf "%.0f", g * 1024 * 1024 * 1024 }'; }
WARN_FREE_BYTES="$(gib "$WARN_FREE_GIB")"
CRIT_FREE_BYTES="$(gib "$CRIT_FREE_GIB")"
# See the header: the floor is meaningful only when it is a small fraction of
# capacity. 4x the warning floor = the floor is <= 25% of the volume.
FLOOR_MIN_BYTES=$((4 * WARN_FREE_BYTES))

human() {
  awk -v b="$1" 'BEGIN {
    split("B KiB MiB GiB TiB PiB", u, " "); i = 1
    while (b >= 1024 && i < 6) { b /= 1024; i++ }
    if (i == 1) printf "%.0f %s", b, u[i]; else printf "%.1f %s", b, u[i]
  }'
}

sev_name() { case "$1" in 0) echo OK ;; 1) echo WARN ;; 2) echo CRIT ;; esac; }
max_sev() { [ "$1" -ge "$2" ] && echo "$1" || echo "$2"; }

json_escape() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

# ---------- collect ----------
# findmnt reads mountinfo and does not stat filesystems, so enumeration itself
# cannot block on a dead NFS server. Each df call is bounded separately.
rc=0
mounts_raw="$(findmnt -rno TARGET,FSTYPE,SOURCE 2>/dev/null)" || rc=$?
[ "$rc" -eq 0 ] || die "findmnt failed (rc=$rc)" 3

HOSTNAME_S="$(hostname)"
NOW="$(date -Is)"
GLOBAL_SEV=0
HAD_ERROR=0
N_OK=0; N_WARN=0; N_CRIT=0

TEXT_ROWS=()
JSON_ROWS=()
R_MOUNT=(); R_STATUS=(); R_ITOTAL=(); R_IUSED=(); R_IFREE=(); R_IPCT=()
TEXT_ERRORS=()
JSON_ERRORS=()

# findmnt -r escapes whitespace in targets/sources, so plain word splitting is
# safe here.
while IFS=' ' read -r mount fstype source; do
  [ -n "${mount:-}" ] || continue
  [[ "$fstype" =~ $FS_TYPES_RE ]] || continue

  rc=0
  df_out="$(timeout "$DF_TIMEOUT" df -B1 --output=size,used,avail,pcent -- "$mount" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$df_out" ]; then
    if [ "$rc" -eq 124 ]; then msg="df timed out after ${DF_TIMEOUT}s (stale NFS mount?)"
    else msg="df failed (rc=$rc)"; fi
    TEXT_ERRORS+=("$(printf '%-5s %-24s %s' UNKN "$mount" "$msg")")
    JSON_ERRORS+=("$(printf '{"mount":"%s","error":"%s"}' \
      "$(json_escape "$mount")" "$(json_escape "$msg")")")
    HAD_ERROR=1
    continue
  fi

  size=0 used=0 avail=0 cap=""
  read -r size used avail cap <<<"$(printf '%s\n' "$df_out" | tail -n1)" || true
  cap="${cap%\%}"
  if ! [[ $size =~ ^[0-9]+$ && $used =~ ^[0-9]+$ && $avail =~ ^[0-9]+$ ]]; then
    TEXT_ERRORS+=("$(printf '%-5s %-24s %s' UNKN "$mount" "unexpected df output")")
    JSON_ERRORS+=("$(printf '{"mount":"%s","error":"unexpected df output"}' \
      "$(json_escape "$mount")")")
    HAD_ERROR=1
    continue
  fi
  if [ -z "$cap" ] || ! [[ $cap =~ ^[0-9]+$ ]]; then
    total=$((used + avail))
    if [ "$total" -gt 0 ]; then cap=$((used * 100 / total)); else cap=0; fi
  fi

  # Inodes are informational: a filesystem without an inode table reports 0,
  # and failure to read them does not invalidate the capacity data above.
  itotal=0; iused=0; ifree=0; ipct=""
  rc=0
  df_i="$(timeout "$DF_TIMEOUT" df -B1 --output=itotal,iused,iavail,ipcent -- "$mount" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ] && [ -n "$df_i" ]; then
    read -r itotal iused ifree ipct <<<"$(printf '%s\n' "$df_i" | tail -n1)" || true
    ipct="${ipct%\%}"
    [[ $ipct =~ ^[0-9]+$ ]] || ipct=""
    [[ $itotal =~ ^[0-9]+$ ]] || itotal=0
    [[ $iused =~ ^[0-9]+$ ]] || iused=0
    [[ $ifree =~ ^[0-9]+$ ]] || ifree=0
  fi

  sev=0
  reasons=()
  if [ "$cap" -ge "$WARN_PCT" ]; then
    sev=1
    reasons+=("used ${cap}%")
  fi
  if [ "$cap" -ge "$CRIT_PCT" ]; then sev=2; fi
  if [ "$size" -ge "$FLOOR_MIN_BYTES" ]; then
    if [ "$avail" -lt "$WARN_FREE_BYTES" ]; then
      sev="$(max_sev "$sev" 1)"
      reasons+=("free $(human "$avail")")
    fi
    if [ "$avail" -lt "$CRIT_FREE_BYTES" ]; then sev="$(max_sev "$sev" 2)"; fi
  fi
  if [ -n "$ipct" ] && [ "$itotal" -gt 0 ]; then
    if [ "$ipct" -ge "$WARN_INODE_PCT" ]; then
      sev="$(max_sev "$sev" 1)"
      reasons+=("inodes ${ipct}%")
    fi
    if [ "$ipct" -ge "$CRIT_INODE_PCT" ]; then sev="$(max_sev "$sev" 2)"; fi
  fi

  case "$sev" in
    0) N_OK=$((N_OK + 1)) ;;
    1) N_WARN=$((N_WARN + 1)) ;;
    2) N_CRIT=$((N_CRIT + 1)) ;;
  esac
  GLOBAL_SEV="$(max_sev "$GLOBAL_SEV" "$sev")"

  status="$(sev_name "$sev")"
  if [ "${#reasons[@]}" -gt 0 ]; then reason="${reasons[*]}"; else reason="ok"; fi

  TEXT_ROWS+=("$(printf '%-5s %-24s %-6s %9s %9s %9s %5s %s' \
    "$status" "$mount" "$fstype" "$(human "$size")" "$(human "$used")" \
    "$(human "$avail")" "${cap}%" "$reason")")
  R_MOUNT+=("$mount"); R_STATUS+=("$status"); R_ITOTAL+=("$itotal")
  R_IUSED+=("$iused"); R_IFREE+=("$ifree"); R_IPCT+=("${ipct:-0}")

  json_reasons=""
  for r in "${reasons[@]}"; do
    json_reasons="${json_reasons:+$json_reasons,}\"$(json_escape "$r")\""
  done
  JSON_ROWS+=("$(printf '{"mount":"%s","source":"%s","type":"%s","size_bytes":%s,"used_bytes":%s,"available_bytes":%s,"use_pct":%s,"inodes":{"total":%s,"used":%s,"free":%s,"use_pct":%s},"reasons":[%s],"status":"%s"}' \
    "$(json_escape "$mount")" "$(json_escape "$source")" "$fstype" \
    "$size" "$used" "$avail" "$cap" "$itotal" "$iused" "$ifree" "${ipct:-0}" \
    "$json_reasons" "$status")")
done < <(printf '%s\n' "$mounts_raw")

[ "${#JSON_ROWS[@]}" -gt 0 ] || [ "$HAD_ERROR" -eq 1 ] \
  || die "no filesystems matched the filter (${FS_TYPES_RE})" 3

if [ "$HAD_ERROR" -eq 1 ]; then final_sev=3; else final_sev="$GLOBAL_SEV"; fi
final_name="$(sev_name "$GLOBAL_SEV")"
if [ "$HAD_ERROR" -eq 1 ]; then final_name="UNKNOWN"; fi

# Optional read-only `du`. A failure is reported without hiding capacity data.
du_human=""; du_err=""
if [ -n "$DU_PATH" ]; then
  if [ ! -e "$DU_PATH" ]; then
    du_err="path does not exist"
  else
    rc=0
    du_raw="$(timeout 30 du -x -sh -- "$DU_PATH" 2>/dev/null)" || rc=$?
    if [ "$rc" -eq 0 ] && [ -n "$du_raw" ]; then
      du_human="${du_raw%%$'\t'*}"
    elif [ "$rc" -eq 124 ]; then du_err="du timed out after 30s"
    else du_err="du failed (rc=$rc; needs read permission)"; fi
  fi
  if [ -n "$du_err" ]; then
    TEXT_ERRORS+=("$(printf '%-5s %-24s %s' UNKN "du $DU_PATH" "$du_err")")
    JSON_ERRORS+=("$(printf '{"path":"%s","error":"%s"}' \
      "$(json_escape "$DU_PATH")" "$(json_escape "$du_err")")")
    HAD_ERROR=1
    final_sev=3
    final_name="UNKNOWN"
  fi
fi

if [ "$JSON" -eq 1 ]; then
  joined="$(IFS=,; echo "${JSON_ROWS[*]}")"
  errs="$(IFS=,; echo "${JSON_ERRORS[*]}")"
  du_json=""
  if [ -n "$du_human" ]; then
    du_json="$(printf ',"du":{"path":"%s","size":"%s"}' \
      "$(json_escape "$DU_PATH")" "$(json_escape "$du_human")")"
  fi
  printf '{"host":"%s","generated":"%s","thresholds":{"use_pct":{"warn":%s,"crit":%s},"free_gib":{"warn":%s,"crit":%s,"floor_min_bytes":%s},"inode_pct":{"warn":%s,"crit":%s}},"filesystems":[%s]%s,"errors":[%s],"summary":{"filesystems":%s,"ok":%s,"warning":%s,"critical":%s,"errors":%s,"status":"%s","exit_code":%s}}\n' \
    "$(json_escape "$HOSTNAME_S")" "$NOW" "$WARN_PCT" "$CRIT_PCT" \
    "$WARN_FREE_GIB" "$CRIT_FREE_GIB" "$FLOOR_MIN_BYTES" \
    "$WARN_INODE_PCT" "$CRIT_INODE_PCT" "$joined" "$du_json" "$errs" \
    "${#JSON_ROWS[@]}" "$N_OK" "$N_WARN" "$N_CRIT" "${#JSON_ERRORS[@]}" \
    "$final_name" "$final_sev"
else
  printf 'lab storage report\n'
  printf 'host: %s   time: %s\n' "$HOSTNAME_S" "$NOW"
  printf 'thresholds: used %% warn>=%s crit>=%s | free warn<%s GiB crit<%s GiB | inodes warn>=%s%% crit>=%s%%\n\n' \
    "$WARN_PCT" "$CRIT_PCT" "$WARN_FREE_GIB" "$CRIT_FREE_GIB" \
    "$WARN_INODE_PCT" "$CRIT_INODE_PCT"

  printf '%-5s %-24s %-6s %9s %9s %9s %5s %s\n' \
    STATUS MOUNT TYPE SIZE USED AVAIL USE% REASON
  shown=0
  for row in "${TEXT_ROWS[@]}"; do
    if [ "$QUIET" -eq 1 ] && [ "${row:0:5}" = "OK   " ]; then continue; fi
    printf '%s\n' "$row"
    shown=$((shown + 1))
  done
  if [ "$shown" -eq 0 ]; then
    if [ "$QUIET" -eq 1 ]; then printf '(all filesystems OK)\n'; else printf '(no filesystems reported)\n'; fi
  fi

  if [ "${#TEXT_ERRORS[@]}" -gt 0 ]; then
    printf '\nCOULD NOT READ\n'
    for row in "${TEXT_ERRORS[@]}"; do printf '%s\n' "$row"; done
  fi

  if [ "$QUIET" -eq 0 ]; then
    printf '\n%-5s %-24s %10s %10s %11s %6s\n' STATUS MOUNT INODES IUSED IFREE IUSE%
    found_inodes=0
    for i in "${!R_MOUNT[@]}"; do
      [ "${R_ITOTAL[$i]}" -gt 0 ] || continue
      ipct="${R_IPCT[$i]}"
      isev=0
      if [ "$ipct" -ge "$WARN_INODE_PCT" ]; then isev=1; fi
      if [ "$ipct" -ge "$CRIT_INODE_PCT" ]; then isev=2; fi
      printf '%-5s %-24s %10s %10s %11s %5s%%\n' "$(sev_name "$isev")" "${R_MOUNT[$i]}" \
        "${R_ITOTAL[$i]}" "${R_IUSED[$i]}" "${R_IFREE[$i]}" "$ipct"
      found_inodes=1
    done
    if [ "$found_inodes" -eq 0 ]; then printf '(no inode tables)\n'; fi
  fi

  if [ -n "$du_human" ]; then
    printf '\ndu -sh %s: %s (read-only; -x stays on one filesystem)\n' "$DU_PATH" "$du_human"
  fi

  printf '\nsummary: %s filesystem(s) checked, %s ok, %s warning, %s critical, %s error(s) -> %s (exit %s)\n' \
    "${#JSON_ROWS[@]}" "$N_OK" "$N_WARN" "$N_CRIT" "${#JSON_ERRORS[@]}" \
    "$final_name" "$final_sev"
fi

exit "$final_sev"
