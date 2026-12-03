# SSH key rollout — Windows + Mac → Debian/Ubuntu servers

Files (keep them together in one folder):
- `servers.txt` — one `user@host` per line
- `setup-ssh-key.ps1` — Windows client
- `setup-ssh-key-mac.sh` — Mac client
- `harden-sshd.sh` — runs on a server, turns off password login

## Process
1. Edit `servers.txt`.
2. **Windows:** `powershell -ExecutionPolicy Bypass -File .\setup-ssh-key.ps1`
   (creates key once, adds it to every server, verifies key login)
3. **Mac:** `bash setup-ssh-key-mac.sh`  (same servers.txt)
4. **Windows:** `powershell -ExecutionPolicy Bypass -File .\setup-ssh-key.ps1 -Harden`
   (re-verifies, then disables passwords on each server)
5. Open a new terminal and `ssh user@host` to each server to confirm.

New server later: add it to `servers.txt`, repeat steps 2–4 (already-done servers are skipped/unchanged).

## After passwords are off
- New device: copy its `.pub` to a device that already works and run:
  `type new_key.pub | ssh user@host "cat >> ~/.ssh/authorized_keys"`
- Lost device: delete its line from `~/.ssh/authorized_keys` on each server.
- Locked out: use your host's web/VNC console, delete
  `/etc/ssh/sshd_config.d/01-key-only.conf`, run `sudo systemctl restart ssh`.
- Back up your private keys (`~/.ssh/id_ed25519`) somewhere safe, e.g. a password manager.
