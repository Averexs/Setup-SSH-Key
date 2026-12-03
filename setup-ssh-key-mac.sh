#!/bin/bash
# setup-ssh-key-mac.sh — macOS client: create an SSH key (once), store its
# passphrase in Keychain, and install it on every server in servers.txt.
# Safe to run again; ssh-copy-id skips servers that already have the key.
#
# Usage:  bash setup-ssh-key-mac.sh            (uses servers.txt next to this script)
#         bash setup-ssh-key-mac.sh my-list.txt
#
# Run this BEFORE you disable passwords on the servers.

set -euo pipefail

LIST="${1:-$(cd "$(dirname "$0")" && pwd)/servers.txt}"
KEY="$HOME/.ssh/id_ed25519"

[ -f "$LIST" ] || { echo "Server list not found: $LIST"; exit 1; }

mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"

# 1. Key pair (created once)
if [ ! -f "$KEY" ]; then
  echo "Creating new key $KEY (choose a passphrase when asked)"
  ssh-keygen -t ed25519 -a 100 -C "$(whoami)@$(scutil --get LocalHostName 2>/dev/null || hostname -s)" -f "$KEY"
fi

# 2. Remember the passphrase in macOS Keychain
if ! grep -qs 'UseKeychain' "$HOME/.ssh/config"; then
  printf '\nHost *\n  AddKeysToAgent yes\n  UseKeychain yes\n  IdentityFile ~/.ssh/id_ed25519\n' >> "$HOME/.ssh/config"
  chmod 600 "$HOME/.ssh/config"
fi
ssh-add --apple-use-keychain "$KEY" 2>/dev/null || ssh-add -K "$KEY" 2>/dev/null || true

# 3. Install on each server (list read on fd 3 so ssh can use the terminal)
summary=""
while IFS= read -r line <&3 || [ -n "$line" ]; do
  s=$(printf '%s' "$line" | sed 's/#.*//' | xargs)
  [ -z "$s" ] && continue
  echo; echo "=== $s ==="
  if ssh-copy-id -i "$KEY.pub" "$s" \
     && ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no "$s" true; then
    echo "Key login verified."; summary+="$s: ok"$'\n'
  else
    echo "FAILED on $s"; summary+="$s: FAILED"$'\n'
  fi
done 3< "$LIST"

echo; echo "Summary"; printf '%s' "$summary"
