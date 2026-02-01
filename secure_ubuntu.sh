#!/usr/bin/env bash
set -euo pipefail

echo "=== Ubuntu Server Hardening Script ==="
echo "This will: update packages, create a sudo user, harden SSH, enable UFW, install Fail2Ban,"
echo "and enable unattended security updates."
echo

if [[ $EUID -ne 0 ]]; then
  echo "Please run as root (use: sudo bash secure_ubuntu.sh)"
  exit 1
fi

read -rp "Enter NEW admin username to create (e.g. alamjeetadmin): " NEWUSER
if [[ -z "${NEWUSER}" ]]; then
  echo "Username cannot be empty."
  exit 1
fi

if id "${NEWUSER}" &>/dev/null; then
  echo "User '${NEWUSER}' already exists."
else
  echo "Creating user '${NEWUSER}'..."
  adduser "${NEWUSER}"
  usermod -aG sudo "${NEWUSER}"
fi

echo
echo "== SSH key setup =="
echo "Paste the PUBLIC SSH key for ${NEWUSER} (single line, starts with ssh-ed25519 or ssh-rsa)."
echo "If you don't have it, type 'skip' to skip key setup for now."
read -rp "Public key (or 'skip'): " PUBKEY

if [[ "${PUBKEY}" != "skip" ]]; then
  HOME_DIR=$(eval echo "~${NEWUSER}")
  mkdir -p "${HOME_DIR}/.ssh"
  chmod 700 "${HOME_DIR}/.ssh"
  touch "${HOME_DIR}/.ssh/authorized_keys"
  chmod 600 "${HOME_DIR}/.ssh/authorized_keys"
  chown -R "${NEWUSER}:${NEWUSER}" "${HOME_DIR}/.ssh"

  if ! grep -qF "${PUBKEY}" "${HOME_DIR}/.ssh/authorized_keys"; then
    echo "${PUBKEY}" >> "${HOME_DIR}/.ssh/authorized_keys"
    chown "${NEWUSER}:${NEWUSER}" "${HOME_DIR}/.ssh/authorized_keys"
  fi

  echo "SSH key added for ${NEWUSER}."
fi

echo
echo "== System updates =="
apt-get update -y
apt-get upgrade -y
apt-get install -y ufw fail2ban unattended-upgrades ca-certificates curl

echo
echo "== Configure UFW firewall =="
ufw default deny incoming
ufw default allow outgoing

# Keep SSH open
ufw allow OpenSSH

# Optional: if you host a website
read -rp "Allow HTTP (80) and HTTPS (443)? (y/n): " ALLOWWEB
if [[ "${ALLOWWEB}" == "y" || "${ALLOWWEB}" == "Y" ]]; then
  ufw allow 80/tcp
  ufw allow 443/tcp
fi

ufw --force enable
ufw status verbose

echo
echo "== Configure Fail2Ban =="
cat >/etc/fail2ban/jail.local <<'EOF'
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 5

[sshd]
enabled = true
EOF

systemctl enable --now fail2ban
fail2ban-client status sshd || true

echo
echo "== Harden SSH =="
SSHD_CONFIG="/etc/ssh/sshd_config"
SSHD_CONFIG_D="/etc/ssh/sshd_config.d"
mkdir -p "${SSHD_CONFIG_D}"

HARDEN_FILE="${SSHD_CONFIG_D}/99-hardening.conf"

# We write settings in a drop-in to avoid breaking distro-managed defaults.
cat > "${HARDEN_FILE}" <<EOF
# --- Hardening drop-in ---
PermitRootLogin no
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no

# limit auth attempts
MaxAuthTries 5

# optional: reduce exposed features
X11Forwarding no
AllowTcpForwarding no
EOF

echo
echo "IMPORTANT: PasswordAuthentication will be set to NO."
echo "Before restarting SSH, confirm you can login using the new user + key."
read -rp "Type 'yes' to restart SSH now (recommended), or anything else to skip: " RESTARTSSH

if [[ "${RESTARTSSH}" == "yes" ]]; then
  sshd -t
  systemctl restart ssh
  echo "SSH restarted with new hardening settings."
else
  echo "Skipped restarting SSH. Run later: sudo sshd -t && sudo systemctl restart ssh"
fi

echo
echo "== Enable unattended security updates =="
dpkg-reconfigure -f noninteractive unattended-upgrades || true
systemctl enable --now unattended-upgrades || true

echo
echo "== Final checks =="
echo "Firewall:"
ufw status numbered || true
echo
echo "Fail2Ban:"
fail2ban-client status sshd || true
echo
echo "SSH effective settings (some may come from defaults):"
sshd -T | egrep 'permitrootlogin|passwordauthentication|pubkeyauthentication|maxauthtries|kbdinteractiveauthentication|x11forwarding|allowtcpforwarding' || true

echo
echo "DONE."
echo "Next: open a NEW terminal and test SSH login:"
echo "  ssh ${NEWUSER}@<server_ip>"
echo
echo "If you get locked out, use your provider console (VNC/serial) to revert SSH config:"
echo "  sudo rm -f /etc/ssh/sshd_config.d/99-hardening.conf && sudo systemctl restart ssh"
