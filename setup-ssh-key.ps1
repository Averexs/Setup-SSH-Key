<#
setup-ssh-key.ps1 — Windows client: create an SSH key (once) and install it on
every server listed in servers.txt. Safe to run again; keys are never duplicated.

Usage (from the folder containing this script):
    powershell -ExecutionPolicy Bypass -File .\setup-ssh-key.ps1
    powershell -ExecutionPolicy Bypass -File .\setup-ssh-key.ps1 -Harden

-Harden  After the key login is verified on a server, also upload and run
         harden-sshd.sh there (turns off password logins). Only use it once
         every device you need (e.g. your Mac) has its key on the servers.
#>
param(
    [string]$ServerList = (Join-Path $PSScriptRoot 'servers.txt'),
    [string]$KeyPath    = (Join-Path $HOME '.ssh\id_ed25519'),
    [switch]$Harden
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) {
    throw 'OpenSSH client not found. Install it: Settings > System > Optional features > OpenSSH Client.'
}

# --- 1. Key pair (created once) ---------------------------------------------
$sshDir = Split-Path $KeyPath
if (-not (Test-Path $sshDir)) { New-Item -ItemType Directory -Path $sshDir | Out-Null }

if (-not (Test-Path $KeyPath)) {
    Write-Host "Creating new key $KeyPath  (choose a passphrase when asked)" -ForegroundColor Cyan
    ssh-keygen -t ed25519 -a 100 -C "$env:USERNAME@$env:COMPUTERNAME" -f $KeyPath
    if ($LASTEXITCODE -ne 0) { throw 'ssh-keygen failed.' }
} else {
    Write-Host "Using existing key $KeyPath" -ForegroundColor Cyan
}
$pub = (Get-Content "$KeyPath.pub" -TotalCount 1).Trim()

# --- 2. ssh-agent so you type the passphrase once ------------------------------
$agent = Get-Service ssh-agent -ErrorAction SilentlyContinue
if ($agent -and $agent.Status -eq 'Running') {
    ssh-add $KeyPath | Out-Null
} else {
    Write-Host @'
ssh-agent is not running, so you'll be asked for your key passphrase on each connection.
To fix permanently, run once in an *Administrator* PowerShell:
    Get-Service ssh-agent | Set-Service -StartupType Automatic; Start-Service ssh-agent
'@ -ForegroundColor Yellow
}

# --- 3. Server list -------------------------------------------------------------
if (-not (Test-Path $ServerList)) { throw "Server list not found: $ServerList" }
$servers = Get-Content $ServerList |
    ForEach-Object { ($_ -replace '#.*$', '').Trim() } |
    Where-Object { $_ }

# Runs on the server. Reads the key from stdin, adds it only if missing,
# and fixes permissions. (No double quotes: keeps Windows PowerShell 5.1 happy.)
$remote = 'umask 077; mkdir -p ~/.ssh && touch ~/.ssh/authorized_keys && ' +
          'tr -d ''\r'' | grep -v ''^$'' > ~/.ssh/.newkey; ' +
          'sed -i -e ''$a\'' ~/.ssh/authorized_keys; ' +
          'if [ ! -s ~/.ssh/.newkey ]; then echo NO_KEY_RECEIVED; ' +
          'elif grep -qxF -f ~/.ssh/.newkey ~/.ssh/authorized_keys; then echo KEY_ALREADY_PRESENT; ' +
          'else cat ~/.ssh/.newkey >> ~/.ssh/authorized_keys; echo KEY_ADDED; fi; ' +
          'rm -f ~/.ssh/.newkey; chmod 700 ~/.ssh; chmod 600 ~/.ssh/authorized_keys'

$hardenScript = Join-Path $PSScriptRoot 'harden-sshd.sh'
$results = @()

foreach ($s in $servers) {
    Write-Host "`n=== $s ===" -ForegroundColor Cyan

    # Install key (password prompt is expected the first time)
    $out = $pub | ssh $s $remote
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Could not connect / install key on $s" -ForegroundColor Red
        $results += [pscustomobject]@{ Server = $s; Key = 'FAILED'; KeyLogin = '-'; Hardened = '-' }
        continue
    }
    Write-Host $out

    # Prove the key works on its own (no password fallback)
    ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no -i $KeyPath $s 'echo KEY_LOGIN_OK' | Out-Null
    $keyOk = ($LASTEXITCODE -eq 0)
    if ($keyOk) { Write-Host 'Key login verified.' -ForegroundColor Green }
    else        { Write-Host 'Key login FAILED - not hardening this server.' -ForegroundColor Red }

    $hardened = '-'
    if ($Harden -and $keyOk) {
        scp -q $hardenScript "${s}:/tmp/harden-sshd.sh"
        ssh -t $s 'sudo bash /tmp/harden-sshd.sh; rm -f /tmp/harden-sshd.sh'
        $hardened = if ($LASTEXITCODE -eq 0) { 'yes' } else { 'FAILED' }
    }

    $results += [pscustomobject]@{
        Server = $s; Key = ($out | Select-Object -Last 1)
        KeyLogin = $(if ($keyOk) { 'ok' } else { 'FAILED' }); Hardened = $hardened
    }
}

Write-Host "`nSummary" -ForegroundColor Cyan
$results | Format-Table -AutoSize
