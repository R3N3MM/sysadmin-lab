#!/usr/bin/env bash
# B06 — threshold test for 06-storage-report.sh.
#
# Creates a disposable 512 MiB ext4 filesystem on a loop device, drives it to
# known fill levels, and asserts both the per-filesystem status and the script's
# exit code. This proves the thresholds work without filling a real disk.
#
# Safety: only touches a mktemp dir under /var/tmp and its loop mount. The trap
# unmounts and removes it on exit or failure. The monitoring script itself is
# never allowed to delete data; this test harness only removes its own scratch
# image.
#
# Run as root on a VM:
#   sudo bash 06-threshold-test.sh /path/to/06-storage-report.sh

set -euo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT="${1:-$HERE/06-storage-report.sh}"
[ -x "$REPORT" ] || { echo "error: report not executable: $REPORT" >&2; exit 3; }
[ "$(id -u)" -eq 0 ] || { echo "error: must run as root (loop mount)" >&2; exit 3; }
command -v mkfs.ext4 >/dev/null || { echo "error: mkfs.ext4 missing" >&2; exit 3; }

IMG_MIB=512
WORK="$(mktemp -d /var/tmp/b06-test.XXXXXX)"
MNT="$WORK/mnt"
IMG="$WORK/fs.img"
FILL="$MNT/fill.bin"
mounted=0

cleanup() {
  set +e
  [ "$mounted" -eq 1 ] && umount "$MNT"
  [ -n "${FILL:-}" ] && rm -f "$FILL"
  rm -rf "$WORK"
}
trap cleanup EXIT

fails=0
pass() { printf 'PASS  %s\n' "$*"; }
bad()  { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }

mkdir -p "$MNT"
truncate -s "${IMG_MIB}M" "$IMG"
mkfs.ext4 -q -F "$IMG"
mount -o loop "$IMG" "$MNT"
mounted=1

check() { # check <name> <EXPECTED> [report args...]
  local name="$1" want="$2"; shift 2
  local json rc got wantrc
  set +e
  json="$("$REPORT" --json "$@")"; rc=$?
  set -e
  got="$(printf '%s\n' "$json" | jq -r --arg m "$MNT" \
    '.filesystems[] | select(.mount == $m) | .status' 2>/dev/null || true)"
  case "$want" in OK) wantrc=0 ;; WARN) wantrc=1 ;; CRIT) wantrc=2 ;; esac
  if [ "$got" = "$want" ] && [ "$rc" -eq "$wantrc" ]; then
    pass "$name: $got (exit $rc)"
  else
    bad "$name: want $want/exit $wantrc, got ${got:-<none>}/exit $rc"
  fi
}

fill_to_pct() { # grow the fill file until df reports >= PCT% used
  local pct="$1" size used target delta cur new
  size=$(df -B1 --output=size "$MNT" | tail -1 | tr -d ' ')
  used=$(df -B1 --output=used "$MNT" | tail -1 | tr -d ' ')
  target=$(( size * pct / 100 ))
  delta=$(( target - used ))
  [ "$delta" -gt 0 ] || return 0
  cur=$(stat -c %s "$FILL" 2>/dev/null || echo 0)
  new=$(( cur + delta ))
  rm -f "$FILL"
  fallocate -l "$new" "$FILL"
}

fill_to_free_mib() { # size the fill file so AVAIL is about MIB MiB
  local mib="$1" avail target
  rm -f "$FILL"
  sync
  avail=$(df -B1 --output=avail "$MNT" | tail -1 | tr -d ' ')
  target=$(( avail - mib * 1024 * 1024 ))
  [ "$target" -gt 0 ] || { bad "cannot leave ${mib} MiB free (avail $avail)"; return 1; }
  fallocate -l "$target" "$FILL"
}

echo "B06 storage report threshold test"
echo "report: $REPORT"
echo "scratch: $MNT (${IMG_MIB} MiB ext4 loop)"
echo

check "empty filesystem, defaults" OK
fill_to_pct 75
check "75% used, warn>=70" WARN --warn 70 --crit 95
fill_to_pct 92
check "92% used, defaults" CRIT

# Absolute free-space floor, isolated from the percentage rules.
fill_to_free_mib 40
check "40 MiB free, floor warn at 50 MiB" WARN --warn 99 --crit 100 --min-free-warn 0.05 --min-free-crit 0.02
fill_to_free_mib 12
check "12 MiB free, floor crit at 20 MiB" CRIT --warn 99 --crit 100 --min-free-warn 0.05 --min-free-crit 0.02

# The floor must be ignored on small volumes (512 MiB < 4 x 0.2 GiB), even
# though only 12 MiB is free: a /boot partition should not be "critical".
check "small-volume floor exemption" OK --warn 100 --crit 100 --min-free-warn 0.2 --min-free-crit 0.15

# Reported percentage must match df for the same mount.
reported=$(df -B1 --output=pcent "$MNT" | tail -1 | tr -d ' %')
# Neutral thresholds: the point is the number, not the status.
from_json=$("$REPORT" --json --warn 100 --crit 100 \
  | jq -r --arg m "$MNT" '.filesystems[] | select(.mount == $m) | .use_pct')
if [ "$reported" = "$from_json" ]; then
  pass "reported use_pct matches df ($reported%)"
else
  bad "reported use_pct $from_json != df $reported"
fi

# Invalid thresholds must be refused, not silently coerced.
set +e
"$REPORT" --warn 500 >/dev/null 2>&1; rc=$?
set -e
if [ "$rc" -eq 3 ]; then pass "invalid --warn 500 rejected (exit 3)"; else bad "invalid --warn accepted (exit $rc)"; fi

set +e
"$REPORT" --min-free-warn 1 --min-free-crit 5 >/dev/null 2>&1; rc=$?
set -e
if [ "$rc" -eq 3 ]; then pass "free-floor order warning<critical rejected (exit 3)"; else bad "free-floor order accepted (exit $rc)"; fi

# Failure isolation: a df shim fails only for the scratch mount. The report
# must still include the real root filesystem, list the scratch mount as an
# error, and exit 3 instead of losing every filesystem.
REAL_DF="$(command -v df)"
mkdir -p "$WORK/bin"
{
  printf '#!/usr/bin/env bash\n'
  printf 'for a in "$@"; do [ "$a" = %q ] && exit 1; done\n' "$MNT"
  printf 'exec %q "$@"\n' "$REAL_DF"
} > "$WORK/bin/df"
chmod +x "$WORK/bin/df"
set +e
out="$(PATH="$WORK/bin:$PATH" "$REPORT" --json)"; rc=$?
set -e
err_mount="$(printf '%s' "$out" | jq -r '.errors[0].mount // empty' 2>/dev/null || true)"
has_root="$(printf '%s' "$out" | jq -r '[.filesystems[].mount] | index("/") != null' 2>/dev/null || true)"
scratch_absent="$(printf '%s' "$out" | jq -r --arg m "$MNT" '[.filesystems[].mount] | index($m) == null' 2>/dev/null || true)"
if [ "$rc" -eq 3 ] && [ "$err_mount" = "$MNT" ] && [ "$has_root" = "true" ] && [ "$scratch_absent" = "true" ]; then
  pass "unreachable mount isolated: root still reported, $MNT in errors, exit 3"
else
  bad "failure isolation: rc=$rc err_mount=${err_mount:-<none>} root=${has_root:-?} scratch_absent=${scratch_absent:-?}"
fi

echo
if [ "$fails" -eq 0 ]; then
  echo "RESULT: all threshold checks passed"
else
  echo "RESULT: $fails check(s) failed"
fi
[ "$fails" -eq 0 ]
