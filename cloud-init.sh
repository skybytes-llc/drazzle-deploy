#!/bin/bash
# ---------------------------------------------------------------------------
# Drazzle Server — Cloud-init script for Oracle Cloud Infrastructure
#
# This script runs automatically on first boot to install and configure
# the Drazzle AI customer support server. It is self-contained and does
# not depend on the Drazzle install.sh script.
# ---------------------------------------------------------------------------

set -euo pipefail
exec > >(tee /var/log/drazzle-cloud-init.log) 2>&1

echo "=== Drazzle cloud-init starting at $(date -u) ==="

# ---------------------------------------------------------------------------
# apt wrapper — retries on lock contention (fresh VMs run unattended-upgrades)
# ---------------------------------------------------------------------------
apt_get() {
  local max_attempts=30
  local attempt=1
  while true; do
    if apt-get "$@" 2>/tmp/apt_err; then
      return 0
    fi
    if grep -qi "Could not get lock\|Unable to acquire\|held by process" /tmp/apt_err 2>/dev/null; then
      if [ "$attempt" -eq 1 ]; then
        echo "[*] Waiting for background apt to finish..."
      fi
      if [ "$attempt" -ge "$max_attempts" ]; then
        echo "[!] Timed out waiting for apt lock after $((attempt * 5))s"
        cat /tmp/apt_err >&2
        return 1
      fi
      sleep 5
      attempt=$((attempt + 1))
    else
      cat /tmp/apt_err >&2
      return 1
    fi
  done
}

# ---------------------------------------------------------------------------
# 1. Install Node.js 20 LTS via NodeSource
# ---------------------------------------------------------------------------
echo "[*] Installing Node.js 20 LTS..."
apt_get update -qq
apt_get install -y -qq curl ca-certificates gnupg
mkdir -p /etc/apt/keyrings
curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
  | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg
echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_20.x nodistro main" \
  > /etc/apt/sources.list.d/nodesource.list
apt_get update -qq
apt_get install -y -qq nodejs
echo "[+] Node.js $(node -v) installed"

# ---------------------------------------------------------------------------
# 2. Create drazzle system user
# ---------------------------------------------------------------------------
echo "[*] Creating system user 'drazzle'..."
if ! id -u drazzle &>/dev/null; then
  useradd --system --shell /bin/false --home-dir /opt/drazzle --create-home drazzle
fi
echo "[+] User 'drazzle' ready"

# ---------------------------------------------------------------------------
# 3. Create directories
# ---------------------------------------------------------------------------
INSTALL_DIR="/opt/drazzle"
DATA_DIR="$INSTALL_DIR/data"

echo "[*] Creating directories..."
mkdir -p "$INSTALL_DIR"
mkdir -p "$DATA_DIR"
mkdir -p "$DATA_DIR/data"
mkdir -p "$DATA_DIR/data/emails"
mkdir -p "$DATA_DIR/data/manuals"
mkdir -p "$DATA_DIR/data/uploads"
mkdir -p "$DATA_DIR/data/local-models"

# ---------------------------------------------------------------------------
# 4. Ensure swap exists (small instances may OOM during npm install)
# ---------------------------------------------------------------------------
if [ "$(swapon --show --noheadings | wc -l)" -eq 0 ]; then
  TOTAL_RAM_MB=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
  if [ "$TOTAL_RAM_MB" -lt 4096 ]; then
    echo "[*] Low memory (${TOTAL_RAM_MB}MB) — creating 2GB swap file..."
    dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
    swapon /swapfile
    grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
    echo "[+] Swap enabled (2GB)"
  fi
fi

# ---------------------------------------------------------------------------
# 5. Download latest Drazzle server release from GitHub
# ---------------------------------------------------------------------------
echo "[*] Fetching latest Drazzle server release..."
TMPDIR=$(mktemp -d)

# Query GitHub API for the latest release
RELEASE_JSON=$(curl -fsSL "https://api.github.com/repos/skybytes/drazzle/releases/latest")

# Extract the tarball URL (asset named drazzle-server-*.tar.gz)
TARBALL_URL=$(echo "$RELEASE_JSON" | node -e "
  const data = JSON.parse(require('fs').readFileSync('/dev/stdin', 'utf8'));
  const asset = (data.assets || []).find(a => a.name.match(/drazzle-server.*\.tar\.gz$/));
  if (asset) {
    console.log(asset.browser_download_url);
  } else {
    // Fallback to tarball_url (source archive)
    console.log(data.tarball_url || '');
  }
")

if [ -z "$TARBALL_URL" ]; then
  echo "[!] Could not find Drazzle server release tarball"
  exit 1
fi

echo "[*] Downloading $TARBALL_URL..."
curl -fsSL -o "$TMPDIR/drazzle-server.tar.gz" "$TARBALL_URL"

echo "[*] Extracting..."
tar -xzf "$TMPDIR/drazzle-server.tar.gz" -C "$TMPDIR"

# Find the extracted directory
TARBALL_ROOT=""
if [ -f "$TMPDIR/drazzle/dist/main/server-entry.js" ]; then
  TARBALL_ROOT="$TMPDIR/drazzle"
else
  for d in "$TMPDIR"/*/; do
    if [ -f "${d}dist/main/server-entry.js" ]; then
      TARBALL_ROOT="$d"
      break
    fi
  done
fi

if [ -z "$TARBALL_ROOT" ] || [ ! -f "$TARBALL_ROOT/dist/main/server-entry.js" ]; then
  echo "[!] Downloaded archive does not contain a valid Drazzle server build"
  rm -rf "$TMPDIR"
  exit 1
fi

echo "[+] Release downloaded and extracted"

# ---------------------------------------------------------------------------
# 6. Copy application files
# ---------------------------------------------------------------------------
echo "[*] Copying application files..."
cp -r "$TARBALL_ROOT/dist" "$INSTALL_DIR/"
cp "$TARBALL_ROOT/package.json" "$INSTALL_DIR/"
[ -f "$TARBALL_ROOT/package-lock.json" ] && cp "$TARBALL_ROOT/package-lock.json" "$INSTALL_DIR/"

# Copy template files to data directory
if [ -f "$TARBALL_ROOT/config.yaml" ] && [ ! -f "$DATA_DIR/config.yaml" ]; then
  cp "$TARBALL_ROOT/config.yaml" "$DATA_DIR/config.yaml"
fi
if [ -d "$TARBALL_ROOT/prompts" ] && [ ! -d "$DATA_DIR/prompts" ]; then
  cp -r "$TARBALL_ROOT/prompts" "$DATA_DIR/prompts"
fi

# Create empty data files if they don't exist
[ ! -f "$DATA_DIR/system_prompt.txt" ] && echo "You are a helpful customer support agent." > "$DATA_DIR/system_prompt.txt"
[ ! -f "$DATA_DIR/feedback_memory.json" ] && echo "[]" > "$DATA_DIR/feedback_memory.json"
[ ! -f "$DATA_DIR/data/products.json" ] && echo '{"products":{},"knowledge_sources":[],"company":{}}' > "$DATA_DIR/data/products.json"

# ---------------------------------------------------------------------------
# 7. Install npm dependencies
# ---------------------------------------------------------------------------
echo "[*] Installing npm dependencies (this may take a few minutes)..."
cd "$INSTALL_DIR"

# Remove Electron-only dependencies — server mode doesn't need them
node -e "
const pkg = require('./package.json');
const electronDeps = ['electron-log', 'bytenode', 'node-llama-cpp'];
for (const dep of electronDeps) {
  delete (pkg.dependencies || {})[dep];
}
delete pkg.devDependencies;
if (pkg.scripts) delete pkg.scripts.postinstall;
require('fs').writeFileSync('package.json', JSON.stringify(pkg, null, 2));
"

npm install --production --no-optional 2>&1 | tail -10
echo "[+] Dependencies installed"

# Install Playwright Chromium for internet search
echo "[*] Installing Playwright browser..."
PLAYWRIGHT_BROWSERS_PATH="$INSTALL_DIR/playwright-browsers" npx playwright install chromium 2>&1 | tail -3 \
  || echo "[!] Playwright install failed — internet search will use DuckDuckGo HTTP only"

# ---------------------------------------------------------------------------
# 8. Admin password and auth secret
# ---------------------------------------------------------------------------
echo "[*] Configuring authentication..."
ADMIN_PASSWORD=$(head -c 32 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c 16)
AUTH_SECRET=$(head -c 48 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c 48)

# Hash the password using Node.js scrypt
PASSWORD_HASH=$(node -e "
const crypto = require('crypto');
const salt = crypto.randomBytes(16).toString('hex');
const hash = crypto.scryptSync(process.argv[1], salt, 64).toString('hex');
console.log(salt + ':' + hash);
" "$ADMIN_PASSWORD")

# ---------------------------------------------------------------------------
# 9. Create initial config.yaml with auth settings
# ---------------------------------------------------------------------------
node -e "
const fs = require('fs');
const yaml = require('./node_modules/js-yaml');
const configPath = '$DATA_DIR/config.yaml';
let config = {};
try { config = yaml.load(fs.readFileSync(configPath, 'utf8')) || {}; } catch {}
config.auth = {
  enabled: true,
  password_hash: '$PASSWORD_HASH',
  secret: '$AUTH_SECRET',
};
fs.writeFileSync(configPath, yaml.dump(config, { lineWidth: -1, sortKeys: false, flowLevel: -1 }));
"
echo "[+] Auth configured"

# ---------------------------------------------------------------------------
# 10. Set ownership
# ---------------------------------------------------------------------------
chown -R drazzle:drazzle "$INSTALL_DIR"

# ---------------------------------------------------------------------------
# 11. Create and start systemd service
# ---------------------------------------------------------------------------
echo "[*] Installing systemd service..."
cat > /etc/systemd/system/drazzle.service << 'SVCEOF'
[Unit]
Description=Drazzle AI Customer Support
After=network.target

[Service]
Type=simple
User=drazzle
Group=drazzle
WorkingDirectory=/opt/drazzle
ExecStart=/usr/bin/node dist/main/server-entry.js --data-dir /opt/drazzle/data
Restart=always
RestartSec=5
Environment=NODE_ENV=production
StandardOutput=journal
StandardError=journal
SyslogIdentifier=drazzle
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/opt/drazzle/data /tmp
ProtectHome=true

[Install]
WantedBy=multi-user.target
SVCEOF

systemctl daemon-reload
systemctl enable drazzle
systemctl start drazzle
echo "[+] Drazzle service started"

# ---------------------------------------------------------------------------
# 12. Open firewall ports (OCI-specific iptables)
#
# Oracle Cloud Ubuntu instances ship with iptables rules that block all
# ingress traffic except SSH, even when the VCN security list allows it.
# We must explicitly open ports in the OS-level firewall.
# ---------------------------------------------------------------------------
echo "[*] Configuring OS-level firewall (iptables)..."

# Open ports by inserting rules into the INPUT chain before the default DROP.
# OCI Ubuntu images use the iptables-persistent package with /etc/iptables/rules.v4.
# We insert at position 6 (after the default OCI ACCEPT rules for lo, established,
# and SSH) to ensure our rules are evaluated before any REJECT/DROP.

# Find the right position: insert before the first REJECT rule in INPUT
INSERT_POS=$(iptables -L INPUT --line-numbers -n 2>/dev/null \
  | grep -i "reject\|drop" | head -1 | awk '{print $1}')

if [ -n "$INSERT_POS" ]; then
  # Insert our rules before the REJECT/DROP rule
  iptables -I INPUT "$INSERT_POS" -p tcp --dport 80 -m state --state NEW -j ACCEPT
  iptables -I INPUT "$((INSERT_POS + 1))" -p tcp --dport 443 -m state --state NEW -j ACCEPT
  iptables -I INPUT "$((INSERT_POS + 2))" -p tcp --dport 8420 -m state --state NEW -j ACCEPT
else
  # No REJECT/DROP found — just append
  iptables -A INPUT -p tcp --dport 80 -m state --state NEW -j ACCEPT
  iptables -A INPUT -p tcp --dport 443 -m state --state NEW -j ACCEPT
  iptables -A INPUT -p tcp --dport 8420 -m state --state NEW -j ACCEPT
fi

# Persist iptables rules across reboots
if command -v netfilter-persistent &>/dev/null; then
  netfilter-persistent save 2>/dev/null || true
elif [ -d /etc/iptables ]; then
  iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
fi

echo "[+] Firewall ports 80, 443, 8420 opened"

# ---------------------------------------------------------------------------
# 12b. Enable SSH password authentication for the Drazzle desktop app
#
# Oracle Ubuntu images use key-only SSH by default. We enable password auth
# so the Drazzle desktop app can connect via SSH for data transfer and
# updates. The root password is set to the same admin password.
# ---------------------------------------------------------------------------
echo "[*] Enabling SSH password authentication..."
echo "root:$ADMIN_PASSWORD" | chpasswd
sed -i 's/^#\?PasswordAuthentication .*/PasswordAuthentication yes/' /etc/ssh/sshd_config
sed -i 's/^#\?PermitRootLogin .*/PermitRootLogin yes/' /etc/ssh/sshd_config
# Also handle the sshd_config.d drop-in that Oracle images may use
if [ -d /etc/ssh/sshd_config.d ]; then
  for f in /etc/ssh/sshd_config.d/*.conf; do
    [ -f "$f" ] && sed -i 's/^PasswordAuthentication no/PasswordAuthentication yes/' "$f"
  done
fi
systemctl restart sshd 2>/dev/null || systemctl restart ssh 2>/dev/null || true
echo "[+] SSH password auth enabled"

# ---------------------------------------------------------------------------
# 13. Save admin password for retrieval
# ---------------------------------------------------------------------------
echo "$ADMIN_PASSWORD" > /opt/drazzle/data/.admin-password
chmod 600 /opt/drazzle/data/.admin-password
chown drazzle:drazzle /opt/drazzle/data/.admin-password

# ---------------------------------------------------------------------------
# 14. Install CLI wrapper
# ---------------------------------------------------------------------------
cat > /usr/local/bin/drazzle << 'CLIEOF'
#!/usr/bin/env bash
exec /usr/bin/node /opt/drazzle/dist/main/server-entry.js --data-dir /opt/drazzle/data "$@"
CLIEOF
chmod +x /usr/local/bin/drazzle

# ---------------------------------------------------------------------------
# 15. Configure log rotation
# ---------------------------------------------------------------------------
if command -v logrotate &>/dev/null; then
  cat > /etc/logrotate.d/drazzle << 'LOGROTATEEOF'
/opt/drazzle/data/drazzle.log {
    daily
    rotate 5
    maxsize 10M
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
}
LOGROTATEEOF
fi

# ---------------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------------
rm -rf "$TMPDIR"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
SERVER_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "UNKNOWN")
echo ""
echo "========================================"
echo "  Drazzle installed and running!"
echo "========================================"
echo ""
echo "  URL:            http://${SERVER_IP}:8420"
echo "  Admin password: ${ADMIN_PASSWORD}"
echo "  Password file:  /opt/drazzle/data/.admin-password"
echo ""
echo "  Retrieve password:  sudo cat /opt/drazzle/data/.admin-password"
echo "  Check status:       sudo systemctl status drazzle"
echo "  View logs:          sudo journalctl -u drazzle -f"
echo ""
echo "=== Drazzle cloud-init finished at $(date -u) ==="
