#!/usr/bin/env bash
# B05 — idempotently create/update the read-only Grafana viewer account.
#
# Run on NC Server from ~/monitoring:
#   ./create-viewer.sh
#
# Reads GRAFANA_ADMIN_PASSWORD and GRAFANA_VIEWER_PASSWORD from .env (600).
# Never prints either password, and never puts a password on a command line.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ENV_FILE:-$HERE/.env}"
BASE="${GRAFANA_URL:-http://127.0.0.1:3000/grafana}"
ADMIN_USER="${GRAFANA_ADMIN_USER:-admin}"
LOGIN="${GRAFANA_VIEWER_LOGIN:-labviewer}"
NAME="${GRAFANA_VIEWER_NAME:-Lab Viewer}"
EMAIL="${GRAFANA_VIEWER_EMAIL:-labviewer@lab.local}"

die() { echo "error: $*" >&2; exit 1; }
[ -r "$ENV_FILE" ] || die "missing $ENV_FILE"
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a
: "${GRAFANA_ADMIN_PASSWORD:?missing GRAFANA_ADMIN_PASSWORD}"
: "${GRAFANA_VIEWER_PASSWORD:?missing GRAFANA_VIEWER_PASSWORD}"
command -v jq >/dev/null || die "jq is required"

umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Build a curl config so the admin password is never in argv.
write_admin_cfg() {
  local out="$1"; shift
  {
    printf 'user = "%s:%s"\n' "$ADMIN_USER" "$GRAFANA_ADMIN_PASSWORD"
    printf '%s\n' "$@"
    printf 'silent\nshow-error\n'
  } > "$out"
}

# 1. Look up the account in the org (Grafana 13: /api/admin/users GET is not
#    available here, but /api/org/users returns userId/login/role).
write_admin_cfg "$work/admin.cfg"
curl --config "$work/admin.cfg" -s "$BASE/api/org/users" -o "$work/users.json"
id="$(jq -r --arg l "$LOGIN" '.[]? | select(.login == $l) | .userId' "$work/users.json" | head -n1)"

if [ -n "$id" ] && [ "$id" != "null" ]; then
  # 2a. Existing account: reset the password and force least privilege.
  printf '{"password":"%s"}' "$GRAFANA_VIEWER_PASSWORD" > "$work/password.json"
  write_admin_cfg "$work/admin.cfg" \
    'request = "PUT"' \
    'header = "Content-Type: application/json"' \
    "data-binary = \"@$work/password.json\"" \
    'write-out = "viewer password updated HTTP %{http_code}\n"'
  curl --config "$work/admin.cfg" "$BASE/api/admin/users/$id/password"

  printf '{"role":"Viewer"}' > "$work/role.json"
  write_admin_cfg "$work/admin.cfg" \
    'request = "PATCH"' \
    'header = "Content-Type: application/json"' \
    "data-binary = \"@$work/role.json\"" \
    'write-out = "viewer role set HTTP %{http_code}\n"'
  curl --config "$work/admin.cfg" "$BASE/api/org/users/$id"
else
  # 2b. New account (OrgId 1 makes it a Viewer by default).
  printf '{"name":"%s","email":"%s","login":"%s","password":"%s","OrgId":1}' \
    "$NAME" "$EMAIL" "$LOGIN" "$GRAFANA_VIEWER_PASSWORD" > "$work/user.json"
  write_admin_cfg "$work/admin.cfg" \
    'request = "POST"' \
    'header = "Content-Type: application/json"' \
    "data-binary = \"@$work/user.json\"" \
    'write-out = "viewer create HTTP %{http_code}\n"'
  curl --config "$work/admin.cfg" "$BASE/api/admin/users"
fi
