#!/usr/bin/env bash
# A03 — permission test matrix. Run as root on nc-server.
# Each test runs the action as the real user and compares against the expected outcome.
set -uo pipefail

PASS=0; FAIL=0

t() { # t "<who> <what>" "<allow|deny>" cmd...
  local label="$1" expect="$2"; shift 2
  if "$@" >/dev/null 2>&1; then got=allow; else got=deny; fi
  if [ "$got" = "$expect" ]; then
    printf 'PASS | %-58s | %s\n' "$label" "$got"; PASS=$((PASS+1))
  else
    printf 'FAIL | %-58s | expected %s, got %s\n' "$label" "$expect" "$got"; FAIL=$((FAIL+1))
  fi
}

rm -f /srv/projects/shared/{alice,carol,bob}-file.txt

echo "=== shared (developers rwx, readers r-x, others none, setgid) ==="
t "alice (developers) creates file in shared"   allow sudo -u alice touch /srv/projects/shared/alice-file.txt
t "bob (readers) creates file in shared"        deny  sudo -u bob   touch /srv/projects/shared/bob-file.txt
t "carol (both) creates file in shared"         allow sudo -u carol touch /srv/projects/shared/carol-file.txt
echo "  -> group of alice's new file: $(stat -c '%G' /srv/projects/shared/alice-file.txt)"
t "bob (readers) reads alice's file"            allow sudo -u bob   cat /srv/projects/shared/alice-file.txt
t "bob (readers) deletes alice's file"          deny  sudo -u bob   rm -f /srv/projects/shared/alice-file.txt
t "bob (readers) lists shared directory"        allow sudo -u bob   ls /srv/projects/shared

echo
echo "=== private (labadmin only, 700) ==="
t "alice lists private"                          deny sudo -u alice ls /srv/projects/private
t "bob lists private"                            deny sudo -u bob   ls /srv/projects/private
t "carol reads private"                          deny sudo -u carol ls /srv/projects/private

echo
echo "=== public (everyone read-only, 755) ==="
t "alice reads public/readme.txt"                allow sudo -u alice cat /srv/projects/public/readme.txt
t "bob reads public/readme.txt"                  allow sudo -u bob   cat /srv/projects/public/readme.txt
t "carol reads public/readme.txt"                allow sudo -u carol cat /srv/projects/public/readme.txt
t "alice writes to public"                       deny  sudo -u alice touch /srv/projects/public/alice.txt
t "bob deletes public/readme.txt"                deny  sudo -u bob   rm -f /srv/projects/public/readme.txt

echo
echo "=== traversal ==="
t "alice can traverse /srv/projects"             allow sudo -u alice ls /srv/projects
t "bob cannot write /srv/projects itself"        deny  sudo -u bob   touch /srv/projects/bob.txt

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
