#!/usr/bin/env bash
# A06 — install Docker Engine from the official Docker apt repository (not snap).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

. /etc/os-release

apt-get update -q
apt-get install -y -q ca-certificates curl gnupg

install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

cat > /etc/apt/sources.list.d/docker.list <<EOF
deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable
EOF

apt-get update -q
apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

systemctl enable --now docker

usermod -aG docker labadmin

echo "--- versions ---"
docker --version
docker compose version
systemctl is-active docker
echo "--- groups ---"
id labadmin
