#!/usr/bin/env bash
# harden-sshd.sh — switch a Debian/Ubuntu server to SSH key-only login.
#
# Run ON THE SERVER with sudo, as the user you normally log in as:
#     sudo bash harden-sshd.sh
#
# Safe to run more than once. It will refuse to continue if your account
# has no authorized key, and it rolls back automatically if the new config
# is invalid. Existing SSH sessions are NOT dropped by the restart.
#
# Set FORCE=1 to skip the "no key login seen in logs" confirmation.

set -euo pipefail

DROPIN_DIR=/etc/ssh/sshd_config.d
DROPIN="$DROPIN_DIR/01-key-only.conf"   # "01-" so it wins over 50-cloud-init.conf
MAIN=/etc/ssh/sshd_config
STAMP=$(date +%Y%m%d-%H%M%S)

red()   { printf '\033[31m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }
yellow(){ printf '\033[33m%s\033[0m\n' "$*"; }

if [[ $EUID -ne 0 ]]; then
  red "Run this with sudo:  sudo bash $0"; exit 1
fi

TARGET_USER="${SUDO_USER:-root}"
HOME_DIR=$(getent passwd "$TARGET_USER" | cut -d: -f6)
AK="$HOME_DIR/.ssh/authorized_keys"

echo "Server:       $(hostname)  ($(. /etc/os-release && echo "$PRETTY_NAME"))"
echo "Login user:   $TARGET_USER"
echo "Keys file:    $AK"
echo

# --- 1. Make sure this user actually has a key installed -------------------
count=$(grep -cE '^[[:space:]]*(ssh-|ecdsa-|sk-)' "$AK" 2>/dev/null || true)
if [[ "${count:-0}" -lt 1 ]]; then
  red "No public keys found in $AK."
  red "Add your key first (run the client script), then re-run this. Nothing changed."
  exit 1
fi
green "Found $count key(s) for $TARGET_USER."

# Fix permissions — sshd silently ignores keys if these are too open.
chown "$TARGET_USER": "$HOME_DIR/.ssh" "$AK"
chmod 700 "$HOME_DIR/.ssh"
chmod 600 "$AK"
chmod go-w "$HOME_DIR"

# --- 2. Look for proof that a key login has actually worked -----------------
seen=no
if journalctl -u ssh --since "-30 days" --no-pager 2>/dev/null | grep -q "Accepted publickey for $TARGET_USER "; then
  seen=yes
elif grep -qs "Accepted publickey for $TARGET_USER " /var/log/auth.log /var/log/auth.log.1; then
  seen=yes
fi

if [[ $seen == yes ]]; then
  green "Confirmed: $TARGET_USER has logged in with a key recently."
elif [[ "${FORCE:-0}" != 1 ]]; then
  yellow "I can't find a successful key login for $TARGET_USER in the logs."
  yellow "If you disable passwords now and your key doesn't work, you'll be locked out."
  read -r -p "Type YES if you have tested key login and want to continue: " ans
  [[ "$ans" == "YES" ]] || { echo "Aborted. Nothing changed."; exit 1; }
fi

# --- 3. Root login policy ---------------------------------------------------
if [[ "$TARGET_USER" == root ]]; then
  ROOT_POLICY=prohibit-password   # you log in as root, so keep root (key only)
  yellow "You're logged in as root directly: root stays allowed, but key-only."
else
  ROOT_POLICY=no
fi

# --- 4. Make sure the drop-in folder is actually read -----------------------
cp -a "$MAIN" "$MAIN.bak-$STAMP"
mkdir -p "$DROPIN_DIR"
if ! grep -qiE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$MAIN"; then
  yellow "Older sshd_config without Include line — adding it at the top."
  sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' "$MAIN"
fi

# --- 5. Write the settings ----------------------------------------------------
[[ -f "$DROPIN" ]] && cp -a "$DROPIN" "$DROPIN.bak-$STAMP"
cat > "$DROPIN" <<EOF
# Managed by harden-sshd.sh ($STAMP)
# Key-only SSH. To undo: delete this file and run: sudo systemctl restart ssh
PubkeyAuthentication yes
PasswordAuthentication no
# Older name for KbdInteractiveAuthentication; works on old and new OpenSSH
ChallengeResponseAuthentication no
PermitRootLogin $ROOT_POLICY
EOF
chmod 644 "$DROPIN"

rollback() {
  red "Rolling back."
  cp -a "$MAIN.bak-$STAMP" "$MAIN"
  if [[ -f "$DROPIN.bak-$STAMP" ]]; then cp -a "$DROPIN.bak-$STAMP" "$DROPIN"; else rm -f "$DROPIN"; fi
  exit 1
}

# --- 6. Validate before touching the running service ------------------------
mkdir -p /run/sshd   # needed for 'sshd -t' on socket-activated Ubuntu
if ! sshd -t; then
  red "sshd config test failed."; rollback
fi

effective=$(sshd -T 2>/dev/null)
if ! grep -qx 'passwordauthentication no' <<<"$effective"; then
  red "Something else is overriding PasswordAuthentication:"
  grep -rn -i 'PasswordAuthentication' "$MAIN" "$DROPIN_DIR" || true
  rollback
fi
if ! grep -qx 'pubkeyauthentication yes' <<<"$effective"; then
  red "Public key authentication is not enabled after the change."; rollback
fi

# --- 7. Apply ----------------------------------------------------------------
systemctl restart ssh
green "Done. SSH on $(hostname) now accepts keys only."
echo
grep -E '^(passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|permitrootlogin) ' <<<"$effective"
echo
yellow "KEEP THIS SESSION OPEN. In a NEW terminal, confirm you can still log in."
yellow "Backups: $MAIN.bak-$STAMP"
