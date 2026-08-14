#!/bin/bash

# ==============================================================================
# Mattermost Autonomous Installation Script for Ubuntu Server
# Based on Official Deployment Guide: https://docs.mattermost.com/deployment-guide/server/deploy-linux.html
# ==============================================================================

# Exit immediately if a command exits with a non-zero status
set -e

# --- CONFIGURATION (Change these if necessary) ---
MM_VERSION="9.5.1" # Check for latest version at mattermost.com/download
MM_USER="mattermost"
MM_GROUP="mattermost"
MM_HOME="/opt/mattermost"
MM_BIN="${MM_HOME}/bin"
DB_PASSWORD="SecurePassword123!" # Change this for production!
DB_NAME="mattermost"
DB_USER="mmuser"

# Colors for output
GREEN='\033[0;32m'
BLUE='\033[0;34m'
RED='\033[0;31m'
NC='\033[0m' # No Color

log() { echo -e "${BLUE}[INFO]${NC} $1"; }
success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
error() { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# 1. Root check
if [[ $EUID -ne 0 ]]; then
   error "This script must be run as root (use sudo)"
fi

log "Starting Mattermost Autonomous Installation..."

# 2. Update System and Install Dependencies
log "Updating system and installing dependencies..."
apt-get update -y
apt-get install -y curl wget gnupg2 software-properties-common

# 3. Install PostgreSQL
log "Installing PostgreSQL..."
apt-get install -y postgresql postgresql-contrib
systemctl enable postgresql
systemctl start postgresql

# 4. Configure Database
log "Configuring PostgreSQL database and user..."
# Create database user and database without interactive prompt
sudo -u postgres psql -c "CREATE USER $DB_USER WITH PASSWORD '$DB_PASSWORD';"
sudo -u postgres psql -c "CREATE DATABASE $DB_NAME WITH OWNER $DB_USER;"
sudo -u postgres psql -c "GRANT ALL PRIVILEGES ON DATABASE $DB_NAME TO $DB_USER;"
# Fix for Postgres 15+ schema permissions
sudo -u postgres psql -d $DB_NAME -c "GRANT ALL ON SCHEMA public TO $DB_USER;"

# 5. Create Mattermost System User
log "Creating Mattermost system user..."
if id "$MM_USER" &>/dev/null; then
    log "User $MM_USER already exists, skipping..."
else
    useradd --system --user-group --home-dir $MM_HOME --shell /bin/bash $MM_USER
fi

# 6. Download and Install Mattermost Server
log "Downloading Mattermost version $MM_VERSION..."
wget https://releases.mattermost.com/${MM_VERSION}/mattermost-${MM_VERSION}-linux-amd64.tar.gz
tar -xvzf mattermost-${MM_VERSION}-linux-amd64.tar.gz
# Move the extracted folder content to /opt/mattermost
rm -rf $MM_HOME
mv mattermost ${MM_VERSION} $MM_HOME # Handle potential folder nesting from tar
# Correct folder structure if tar created a subfolder
if [ ! -f "$MM_HOME/bin/mattermost" ]; then
    mv $MM_HOME/mattermost* $MM_HOME/
fi
rm -rf mattermost-${MM_VERSION}-linux-amd64.tar.gz

# Set permissions
chown -R $MM_USER:$MM_GROUP $MM_HOME
chmod -R g+w $MM_HOME

# 7. Configure Mattermost (config.json)
log "Configuring Mattermost config.json..."
# We use 'sed' to replace the default Postgres settings with our variables
CONFIG_FILE="$MM_HOME/config/config.json"

# Update Driver to postgres
sed -i 's/"Driver": "mysql"/"Driver": "postgres"/g' $CONFIG_FILE
# Update DataSource (Connection String)
# Format: "postgres://mmuser:SecurePassword123!@localhost:5432/mattermost?sslmode=disable&connect_timeout=10"
DSN="postgres://$DB_USER:$DB_PASSWORD@localhost:5432/$DB_NAME?sslmode=disable&connect_timeout=10"
sed -i "s|\"DataSource\": \".*\"|\"DataSource\": \"$DSN\"|g" $CONFIG_FILE

# 8. Create Systemd Service File
log "Creating systemd service..."
cat <<EOF > /lib/systemd/system/mattermost.service
[Unit]
Description=Mattermost
After=network.target postgresql.service
Wants=postgresql.service

[Service]
Type=notify
ExecStart=$MM_BIN/mattermost
User=$MM_USER
Group=$MM_GROUP
WorkingDirectory=$MM_HOME
Restart=always
RestartSec=10
LimitNOFILE=49152

[Install]
WantedBy=multi-user.target
EOF

# 9. Start Mattermost
log "Starting Mattermost server..."
systemctl daemon-reload
systemctl enable mattermost
systemctl start mattermost

# 10. Final Health Check
log "Verifying installation..."
sleep 5
if systemctl is-active --quiet mattermost; then
    success "Mattermost is running successfully!"
else
    error "Mattermost failed to start. Check logs with: journalctl -u mattermost"
fi

# 11. Firewall Setup (UFW)
if command -v ufw > /dev/null; then
    log "Configuring firewall to allow port 8065..."
    ufw allow 8065/tcp
fi

echo "--------------------------------------------------------------------------------"
echo -e "${GREEN}✅ INSTALLATION COMPLETE${NC}"
echo "--------------------------------------------------------------------------------"
echo "Mattermost is now running on: http://$(hostname -I | awk '{print $1}'):8065"
echo "Database User: $DB_USER"
echo "Database Pass: $DB_PASSWORD"
echo "Mattermost Home: $MM_HOME"
echo "--------------------------------------------------------------------------------"
echo "Next Step: Open your browser and complete the Setup Wizard."
