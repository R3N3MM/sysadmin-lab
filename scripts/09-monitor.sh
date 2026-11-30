#!/usr/bin/env bash
# A09 — resource monitoring under controlled load (run on nc-server)
# Usage: sudo bash 09-monitor.sh
set -u
sec() { echo; echo "===== $* ====="; }
hr()  { printf '%s\n' "------------------------------------------------------------"; }

sec "BASELINE $(date -Is)"
uptime
echo "cpus: $(nproc)"
free -m
hr
echo "vmstat 1 5 (r=run queue, b=blocked, si/so=swap, wa=io wait):"
vmstat 1 5
hr
echo "mpstat 1 2 (per-core):"
mpstat 1 2
hr
echo "iostat -xz 1 2:"
iostat -xz 1 2
hr
echo "disk:"
df -h /
hr
echo "top 5 processes by cpu:"
ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -6

sec "CPU STRESS — stress-ng --cpu 2 for 45s (2 vCPU)"
( mpstat -P ALL 1 45 > /tmp/a09-cpu-mpstat.txt ) & S1=$!
( vmstat 1 45           > /tmp/a09-cpu-vmstat.txt ) & S2=$!
sleep 1
stress-ng --cpu 2 --timeout 45s --metrics-brief 2>&1 | tail -12
wait "$S1" "$S2" 2>/dev/null
hr
echo "load average during stress (1-min column, last 8 samples):"
awk 'NR>2 {print $1}' /tmp/a09-cpu-vmstat.txt | tail -8 | tr '\n' ' '; echo
echo "cpu idle % during stress (per core, last 5 samples):"
grep -E '^(Average|[0-9]{2}:[0-9]{2}:[0-9]{2})' /tmp/a09-cpu-mpstat.txt | tail -5
hr
echo "who used the cpu (top 3 at end of run):"
ps -eo pid,comm,%cpu --sort=-%cpu | head -4

sec "MEMORY STRESS — stress-ng --vm 1 --vm-bytes 1G for 30s"
( vmstat 1 32 > /tmp/a09-mem-vmstat.txt ) & S3=$!
( for i in $(seq 1 16); do free -m | awk 'NR==2{printf "%s used=%sMi avail=%sMi\n", strftime("%H:%M:%S"), $3, $7}'; sleep 2; done > /tmp/a09-mem-free.txt ) & S4=$!
sleep 1
stress-ng --vm 1 --vm-bytes 1G --timeout 30s --metrics-brief 2>&1 | tail -10
kill "$S4" 2>/dev/null; wait "$S3" 2>/dev/null
hr
echo "free -m samples during stress:"
cat /tmp/a09-mem-free.txt
hr
echo "vmstat during stress (free column drops; si/so stay 0 means no swap):"
awk 'NR==1 || NR%4==0' /tmp/a09-mem-vmstat.txt

sec "DISK STRESS — stress-ng --hdd 2 --hdd-bytes 256M for 30s"
( iostat -xz 1 32 > /tmp/a09-disk-iostat.txt ) & S5=$!
sleep 1
TMPDIR=/var/tmp stress-ng --hdd 2 --hdd-bytes 256M --timeout 30s --metrics-brief 2>&1 | tail -10
wait "$S5" 2>/dev/null
hr
echo "iostat during stress (device sda, last samples):"
awk '/^(Device|sda)/' /tmp/a09-disk-iostat.txt | tail -8
hr
echo "disk after:"
df -h /

sec "RECOVERY $(date -Is)"
uptime
free -m
hr
echo "top 4 processes after (nothing should be stressing):"
ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -5

sec "SAR (live, 1s samples)"
sar -u 1 3
hr
sar -r 1 2
