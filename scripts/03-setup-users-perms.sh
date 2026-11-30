#!/usr/bin/env bash
# A03 — users, groups, directories and permissions on nc-server.
# Idempotent: safe to re-run. Run as root.
set -euo pipefail

# ---- groups -----------------------------------------------------------------
groupadd -f developers
groupadd -f readers

# ---- users (created without passwords: they are only used via `sudo -u`) -----
for u in alice bob carol; do
  id "$u" >/dev/null 2>&1 || useradd -m -s /bin/bash "$u"
done

# alice: developers | bob: readers | carol: developers + readers
usermod -aG developers alice
usermod -aG readers    bob
usermod -aG developers,readers carol

# ---- directory tree ---------------------------------------------------------
mkdir -p /srv/projects/{shared,private,public}

# shared: developers rwx (setgid so new files inherit the group),
#         readers r-x via ACL, others none.
chown root:developers /srv/projects/shared
chmod 2770 /srv/projects/shared
setfacl -m g:readers:r-x /srv/projects/shared

# private: owner (labadmin) only
chown labadmin:labadmin /srv/projects/private
chmod 700 /srv/projects/private

# public: everyone may read, nobody but root may write
chown root:root /srv/projects/public
chmod 755 /srv/projects/public
printf 'Public read-only drop: everyone can read this file.\n' > /srv/projects/public/readme.txt
chmod 644 /srv/projects/public/readme.txt

# parent must be traversable by all three users
chmod 755 /srv/projects

echo "--- groups ---"
getent group developers readers
echo "--- memberships ---"
id alice; id bob; id carol
echo "--- tree ---"
ls -ld /srv/projects /srv/projects/* 
echo "--- ACL on shared ---"
getfacl -p /srv/projects/shared
