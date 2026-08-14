#!/bin/bash
set -euo pipefail

# --- edit these ---
MM_VERSION="10.5.1"   # check https://docs.mattermost.com for current
MM_USER="mattermost"
MM_HOME="/opt/mattermost"
DB_NAME="mattermost"
DB_USER="mmuser"
DB_PASS="ChangeThisStrongPassword"
SITE_URL="http://localhost:8065"
# ------------------

export DEBIAN_FRONTEND=noninteractive

if [[ $EUID -ne 0 ]]; then
  echo "Run as root (sudo)."
  exit 1
fi

apt-get update -y
apt-get install -y ca-certificates curl wget tar postgresql postgresql-contrib

systemctl enable --now postgresql

# DB (idempotent-ish)
sudo -u postgres psql -v ON_ERROR_STOP=1 <<SQL
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${DB_USER}') THEN
    CREATE USER ${DB_USER} WITH PASSWORD '${DB_PASS}';
  END IF;
END
\$\$;
SELECT 'CREATE DATABASE ${DB_NAME} OWNER ${DB_USER}'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${DB_NAME}')\gexec
GRANT ALL PRIVILEGES ON DATABASE ${DB_NAME} TO ${DB_USER};
SQL

id -u "${MM_USER}" &>/dev/null || useradd --system --user-group --home-dir "${MM_HOME}" --shell /usr/sbin/nologin "${MM_USER}"

mkdir -p /tmp/mm-install
cd /tmp/mm-install
TARBALL="mattermost-${MM_VERSION}-linux-amd64.tar.gz"
wget -q "https://releases.mattermost.com/${MM_VERSION}/${TARBALL}" -O "${TARBALL}"
rm -rf "${MM_HOME}"
tar -xzf "${TARBALL}" -C /opt
chown -R "${MM_USER}:${MM_USER}" "${MM_HOME}"
chmod -R g+w "${MM_HOME}/data" "${MM_HOME}/logs" "${MM_HOME}/config" "${MM_HOME}/plugins" "${MM_HOME}/client/plugins" 2>/dev/null || true

CONFIG="${MM_HOME}/config/config.json"
# Minimal DataSource + SiteURL via python3 (present on Ubuntu server)
apt-get install -y python3
python3 - <<PY
import json
p = "${CONFIG}"
with open(p) as f:
    c = json.load(f)
c.setdefault("SqlSettings", {})
c["SqlSettings"]["DriverName"] = "postgres"
c["SqlSettings"]["DataSource"] = "postgres://${DB_USER}:${DB_PASS}@localhost:5432/${DB_NAME}?sslmode=disable&connect_timeout=10"
c.setdefault("ServiceSettings", {})
c["ServiceSettings"]["SiteURL"] = "${SITE_URL}"
c["ServiceSettings"]["ListenAddress"] = ":8065"
with open(p, "w") as f:
    json.dump(c, f, indent=2)
PY
chown "${MM_USER}:${MM_USER}" "${CONFIG}"

cat >/etc/systemd/system/mattermost.service <<EOF
[Unit]
Description=Mattermost
After=network.target postgresql.service
Requires=postgresql.service

[Service]
Type=notify
ExecStart=${MM_HOME}/bin/mattermost
TimeoutStartSec=3600
KillMode=mixed
Restart=always
RestartSec=10
WorkingDirectory=${MM_HOME}
User=${MM_USER}
Group=${MM_USER}
LimitNOFILE=49152

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now mattermost

echo "Mattermost should be on port 8065. Open ${SITE_URL} and complete first-user setup."
echo "Change DB_PASS and firewall (ufw allow 8065/tcp) as needed."
