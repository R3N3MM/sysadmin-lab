#!/usr/bin/env bash
# Start the lab VMs only if they are not already running.
# Used by the user systemd unit vbox-lab.service (enabled + linger, so it runs at boot).
set -u

for vm in "NC Server" "Storage Server"; do
  state=$(VBoxManage showvminfo "$vm" --machinereadable 2>/dev/null | sed -n 's/^VMState="\(.*\)"/\1/p')
  case "$state" in
    running|paused)
      echo "$vm: already $state, leaving it alone" ;;
    "")
      echo "$vm: VM not registered" >&2; exit 1 ;;
    *)
      echo "$vm: was '$state', starting headless"
      VBoxManage startvm "$vm" --type headless >/dev/null || exit 1 ;;
  esac
done

# give the guests a moment, then report what is actually up
sleep 5
VBoxManage list runningvms
