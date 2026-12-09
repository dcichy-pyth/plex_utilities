param(
    [Parameter(Position = 0)]
    [ValidateSet("status", "packages", "updates", "logs", "exec", "sudo")]
    [string]$Command = "status",

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$ExtraArgs
)

$ErrorActionPreference = "Stop"
$DefaultOpRef = "op://ITJW/synology-dc-home.direct.quickconnect.to/password"
$DefaultSaTokenPath = Join-Path $env:LOCALAPPDATA "Synology\op-sa-token.xml"

function Get-OpPath {
    $cmd = Get-Command op -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $wingetLink = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links\op.exe"
    if (Test-Path $wingetLink) { return $wingetLink }
    throw "1Password CLI (op) not found. Install it with: winget install AgileBits.1Password.CLI"
}

function Get-OpServiceAccountToken {
    if (-not [string]::IsNullOrEmpty($env:OP_SERVICE_ACCOUNT_TOKEN)) {
        return $env:OP_SERVICE_ACCOUNT_TOKEN
    }
    if (Test-Path -LiteralPath $DefaultSaTokenPath) {
        $sec = Import-Clixml -LiteralPath $DefaultSaTokenPath
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try {
            return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        } finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
    }
    return $null
}

function Invoke-Syno {
    param([string]$RemoteScript)
    $full = "export PATH=/usr/local/bin:/usr/syno/bin:/usr/syno/sbin:/usr/sbin:/sbin:/usr/bin:/bin:`$PATH`n" + ($RemoteScript -replace "`r", "")
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($full))
    ssh -o BatchMode=yes -o ConnectTimeout=10 synology "echo $b64 | base64 -d | sh"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

function Invoke-SynoSudo {
    param([string]$RemoteScript)
    $op = Get-OpPath
    $opRef = if ($env:SYNO_OP_REF) { $env:SYNO_OP_REF } else { $DefaultOpRef }
    $full = "export PATH=/usr/local/bin:/usr/syno/bin:/usr/syno/sbin:/usr/sbin:/sbin:/usr/bin:/bin:`$PATH`n" + ($RemoteScript -replace "`r", "")
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($full))
    $remoteCmd = 'tr -d ''\r'' | sudo -S -p '''' sh -c ''umask 077; f=/tmp/syno_sudo_$$.sh; echo {0} | base64 -d > $f && sh $f </dev/null; rc=$?; rm -f $f; exit $rc''' -f $b64

    $prevToken = $env:OP_SERVICE_ACCOUNT_TOKEN
    $prevBio = $env:OP_BIOMETRIC_UNLOCK_ENABLED
    $saToken = $null
    $pw = $null
    try {
        $saToken = Get-OpServiceAccountToken
        if (-not [string]::IsNullOrEmpty($saToken)) {
            $env:OP_SERVICE_ACCOUNT_TOKEN = $saToken
            $env:OP_BIOMETRIC_UNLOCK_ENABLED = "false"
        }
        $pw = & $op read --no-newline $opRef
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrEmpty($pw)) {
            throw "Failed to read Synology sudo password from 1Password ($opRef)."
        }
        $pw | ssh -T -o BatchMode=yes -o ConnectTimeout=10 synology $remoteCmd
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    } finally {
        $pw = $null
        $saToken = $null
        $env:OP_SERVICE_ACCOUNT_TOKEN = $prevToken
        $env:OP_BIOMETRIC_UNLOCK_ENABLED = $prevBio
    }
}

switch ($Command) {
    "status" {
        Invoke-Syno @'
echo "=== SYSTEM ==="
printf "Host: %s | Model: %s\n" "$(hostname)" "$(cat /proc/sys/kernel/syno_hw_version 2>/dev/null || echo unknown)"
grep -E '^(productversion|buildnumber|smallfixnumber)=' /etc.defaults/VERSION 2>/dev/null
uptime
free -h

echo ""
echo "=== STORAGE ==="
df -h | grep -E '^Filesystem|/dev/md0|/volume[0-9]' || df -h

echo ""
echo "=== RAID (/proc/mdstat) ==="
cat /proc/mdstat 2>/dev/null | head -n 25
'@
    }
    "packages" {
        Invoke-Syno @'
echo "=== INSTALLED PACKAGES & VERSIONS ==="
for pkg in $(synopkg list --name | sort); do
  ver=$(synopkg version "$pkg" 2>/dev/null || echo "-")
  printf "%-28s %s\n" "$pkg" "$ver"
done
echo ""
echo "(Note: live start/stop status via 'synopkg status <pkg>' requires sudo on DSM 7.4)"
'@
    }
    "updates" {
        Invoke-Syno @'
echo "=== AVAILABLE DSM PACKAGE UPDATES ==="
synopkg checkupdateall 2>&1 || true
'@
    }
    "logs" {
        Invoke-Syno @'
echo "=== SYSTEM / SERVICE SUMMARY ==="
echo "Note: /var/log/synopkg.log requires sudo on DSM 7. Showing readable dmesg tail:"
dmesg | tail -n 30 2>&1 || true
'@
    }
    "exec" {
        if (-not $ExtraArgs -or $ExtraArgs.Count -eq 0) {
            Write-Error "Usage: .\scripts\synoctl.ps1 exec <command>"
            exit 1
        }
        Invoke-Syno ($ExtraArgs -join " ")
    }
    "sudo" {
        if (-not $ExtraArgs -or $ExtraArgs.Count -eq 0) {
            Write-Error "Usage: .\scripts\synoctl.ps1 sudo <command>"
            exit 1
        }
        Invoke-SynoSudo ($ExtraArgs -join " ")
    }
}
