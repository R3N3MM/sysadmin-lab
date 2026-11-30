#!/usr/bin/env bash
# lab.sh — single entry point for the sysadmin-lab control plane.
#
# Keeps repetitive VBox/SSH plumbing in one maintained place so tasks don't
# re-implement it inline. Secrets are read at runtime from secrets.env (600)
# and never printed.
#
#   ./scripts/lab.sh status
#   ./scripts/lab.sh up | down
#   ./scripts/lab.sh ssh  nc 'hostname'
#   ./scripts/lab.sh sudo nc 'apt-get update -q'
#   ./scripts/lab.sh scp  nc ./local-file /tmp/remote
#   ./scripts/lab.sh ip   storage
#   ./scripts/lab.sh snap nc A05-pre "before ssh hardening"
#   ./scripts/lab.sh snaps nc
#
set -euo pipefail

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SECRETS="$LAB_DIR/secrets.env"
# A07: once UFW restricts SSH to 192.168.56.0/24, NAT-forwarded SSH (source 10.0.2.2)
# is intentionally blocked. Admin therefore goes over labnet by default.
# LAB_NET=0 falls back to the NAT forwards 2201/2202.
NET_MODE="${LAB_NET:-1}"

export SSH_ASKPASS="$LAB_DIR/scripts/ssh_askpass.sh"
export SSH_ASKPASS_REQUIRE=force
export DISPLAY="${DISPLAY:-:0}"
SSH_OPTS=(-o StrictHostKeyChecking=accept-new
          -o UserKnownHostsFile="$LAB_DIR/.ssh/known_hosts"
          -o ConnectTimeout=10
          -o NumberOfPasswordPrompts=1)

# A05: key-first. The askpass helper above remains only as a bootstrap fallback
# for a freshly built VM where the key is not installed yet.
SSH_KEY="${LAB_SSH_KEY:-$HOME/.ssh/lab_ed25519}"
if [ -f "$SSH_KEY" ]; then
  SSH_OPTS+=(-i "$SSH_KEY" -o IdentitiesOnly=yes -o PreferredAuthentications=publickey,password)
fi

die() { echo "error: $*" >&2; exit 1; }
need_secrets() { [ -r "$SECRETS" ] || die "missing $SECRETS"; }
password() { need_secrets; grep '^LABADMIN_PW=' "$SECRETS" | cut -d= -f2-; }

# nc|nc-server|"NC Server" -> "NC Server" ; storage|... -> "Storage Server"
vm_name() {
  case "${1:-}" in
    nc|nc-server|"NC Server")               echo "NC Server" ;;
    storage|storage-server|"Storage Server") echo "Storage Server" ;;
    *) die "unknown VM '$1' (use nc|storage)" ;;
  esac
}
vm_host() {
  local n; n=$(vm_name "${1:-}")
  if [ "$NET_MODE" = 1 ]; then
    case "$n" in "NC Server") echo 192.168.56.11 ;; "Storage Server") echo 192.168.56.12 ;; esac
  else
    echo 127.0.0.1
  fi
}
vm_port() {
  if [ "$NET_MODE" = 1 ]; then
    echo 22
  else
    case "$(vm_name "${1:-}")" in
      "NC Server")      echo 2201 ;;
      "Storage Server") echo 2202 ;;
    esac
  fi
}
vm_state() {
  VBoxManage showvminfo "$(vm_name "$1")" --machinereadable 2>/dev/null \
    | sed -n 's/^VMState="\(.*\)"/\1/p'
}

cmd_status() {
  echo "== VMs =="
  for v in "NC Server" "Storage Server"; do
    printf '  %-15s %s\n' "$v" "$(vm_state "$v")"
  done
  echo "== forwards (host) =="
  ss -ltn 2>/dev/null | awk 'NR>1 && $4 ~ /127\.0\.0\.1:(2201|2202|8080|8081)$/ {print "  "$4}'
  echo "== lab site =="
  local code
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1:8080 2>/dev/null || true)
  printf '  http://127.0.0.1:8080 -> %s\n' "${code:-down}"
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 http://192.168.56.11 2>/dev/null || true)
  printf '  http://192.168.56.11  -> %s\n' "${code:-down}"
  echo "== proxy =="
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 http://192.168.56.11/app/ 2>/dev/null || true)
  printf '  http://192.168.56.11/app/ -> %s\n' "${code:-down}"
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 http://192.168.56.11:8081/ 2>/dev/null || true)
  printf '  direct :8081 (should be 000)  -> %s\n' "${code:-000}"
  echo "== unit =="
  printf '  vbox-lab.service: %s\n' "$(systemctl --user is-active vbox-lab.service 2>/dev/null || true)"
}

cmd_up()   { "$LAB_DIR/scripts/vbox-lab-start.sh"; }
cmd_down() {
  for v in "Storage Server" "NC Server"; do
    [ "$(vm_state "$v")" = running ] || continue
    echo "shutting down $v (ACPI)"
    VBoxManage controlvm "$v" acpipowerbutton >/dev/null
  done
  for i in $(seq 1 30); do
    [ "$(vm_state "NC Server")" = poweroff ] && [ "$(vm_state "Storage Server")" = poweroff ] && break
    sleep 2
  done
  for v in "NC Server" "Storage Server"; do printf '  %-15s %s\n' "$v" "$(vm_state "$v")"; done
}

cmd_ssh() {
  local vm; vm=$(vm_name "$1"); shift
  [ "$(vm_state "$vm")" = running ] || die "$vm is not running (try: lab.sh up)"
  ssh "${SSH_OPTS[@]}" -p "$(vm_port "$vm")" labadmin@"$(vm_host "$vm")" "$@"
}

cmd_sudo() {
  local vm; vm=$(vm_name "$1"); shift
  [ "$(vm_state "$vm")" = running ] || die "$vm is not running (try: lab.sh up)"
  printf '%s\n' "$(password)" \
    | ssh "${SSH_OPTS[@]}" -p "$(vm_port "$vm")" labadmin@"$(vm_host "$vm")" \
        "sudo -S -p '' bash -c $(printf '%q' "$*")"
}

cmd_scp() {
  local vm; vm=$(vm_name "$1"); shift
  [ $# -ge 2 ] || die "usage: lab.sh scp <vm> <local-src> <remote-dst>"
  scp "${SSH_OPTS[@]}" -P "$(vm_port "$vm")" "$1" labadmin@"$(vm_host "$vm")":"$2"
}

cmd_ip() { cmd_ssh "$1" 'hostname; ip -brief addr show enp0s8 | grep -v "^lo"'; }

cmd_snap() {
  local vm; vm=$(vm_name "$1"); local name="$2"; local desc="${3:-snapshot $name}"
  VBoxManage snapshot "$vm" take "$name" --description "$desc"
}
cmd_snaps() { VBoxManage snapshot "$(vm_name "$1")" list --machinereadable | grep -E 'SnapshotName='; }

usage() { sed -n '4,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

case "${1:-}" in
  status) cmd_status ;;
  up)     cmd_up ;;
  down)   cmd_down ;;
  ssh)    shift; cmd_ssh "$@" ;;
  sudo)   shift; cmd_sudo "$@" ;;
  scp)    shift; cmd_scp "$@" ;;
  ip)     shift; cmd_ip "$@" ;;
  snap)   shift; cmd_snap "$@" ;;
  snaps)  shift; cmd_snaps "$@" ;;
  ""|-h|--help|help) usage ;;
  *) die "unknown command '$1' (try: lab.sh help)" ;;
esac
