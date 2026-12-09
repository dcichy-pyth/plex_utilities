# Synology-DC Operations Guide

This project manages the **Synology-DC** NAS over passwordless SSH from both **TardisOffice** (Windows) and **MacBookProM4-25** (macOS).

## Connection

- **SSH alias:** `ssh synology` (configured in `~/.ssh/config`, or `C:\Users\dcich\.ssh\config` on Windows)
- **Host / Port / User:** `10.1.0.83` (LAN) · port `49152` · user `dcichy` (`administrators` group)
- **Tailscale hostname:** `synology-dc.taila528d0.ts.net` (`100.110.232.66`)
- **Hardware & OS:** Synology **DS920+** (`x86_64`), **DSM 7.4.1**
- **Storage:** `/volume1` (18 TB), encrypted share `/volume1/Forest`, root partition `/dev/md0` (2.3 GB)

## Critical DSM SSH Notes

1. **Always set the full Synology `PATH` in non-interactive SSH commands:**
   ```sh
   export PATH="/usr/local/bin:/usr/syno/bin:/usr/syno/sbin:/usr/sbin:/sbin:$PATH"
   ```
   Without this, `synopkg`, `synosystemctl`, and `synoupgrade` are not found.
2. **Sudo requires a password:** `dcichy` is in `administrators` but `sudo -n` is not enabled. Never ask for passwords in plain chat, print them, or save them to disk.
   - **Preferred (1Password Service Account — seamless, no popups):**
     - **Windows:** `powershell -ExecutionPolicy Bypass -File .\scripts\synoctl.ps1 sudo "<command>"` (loads DPAPI-encrypted token from `%LOCALAPPDATA%\Synology\op-sa-token.xml` or `$env:OP_SERVICE_ACCOUNT_TOKEN`).
     - **macOS:** `./scripts/synoctl.sh sudo "<command>"` (loads token from macOS Keychain service `synology-dc-op-sa-token` or `$OP_SERVICE_ACCOUNT_TOKEN`; store once with `./scripts/synoctl.sh set-token`).
     - Both fetch `op://ITJW/synology-dc-home.direct.quickconnect.to/password` (overrideable via `SYNO_OP_REF`) headlessly via `op read` and pipe it over stdin to `sudo -S -p ''`.
   - **Fallback:** If 1Password CLI is unavailable, use T3 Code's `request_secret` (`delivery: "file"`) and pipe it via stdin to `tr -d '\r' | sudo -S -p '' <command>`.
3. **Protect `/dev/md0` (2.3 GB root partition):** Never stage downloads, logs, or large temp files in `/`, `/root`, or `/var`. Use `/volume1` for temporary staging if needed.

## Helper Script

Use `.\scripts\synoctl.ps1` on Windows (with `-ExecutionPolicy Bypass`) or `./scripts/synoctl.sh` on macOS from this project root:

- `status` — DSM version, uptime, CPU/memory, disk space, RAID health
- `packages` — installed DSM packages and versions
- `updates` — check for DSM package updates (`synopkg checkupdateall`)
- `logs` — recent system/service log summary
- `exec "<cmd>"` — run a non-sudo command with Synology `PATH`
- `sudo "<cmd>"` — run a `sudo` command using the 1Password CLI (`op`) on demand
- `set-token` *(macOS only)* — store the 1Password Service Account token in macOS Keychain

## Common Administration Commands

Run over `ssh synology` (with the `PATH` export above):

### Packages (`synopkg`)
- List packages & versions (no sudo): `synopkg list --name | sort` & `synopkg version <PackageName>`
- Package running/stopped status (requires sudo on DSM 7.4): `sudo synopkg status <PackageName>`
- Check updates (no sudo): `synopkg checkupdateall`
- Install from Synology Package Center: `sudo synopkg install_from_server <PackageName>`
- Upgrade one / all packages: `sudo synopkg upgrade <PackageName>` / `sudo synopkg upgradeall`
- Start / stop / restart a package: `sudo synopkg start|stop|restart <PackageName>`

### DSM OS Updates (`synoupgrade`)
- Check DSM update: `sudo synoupgrade --check`
- Check small/security update: `sudo synoupgrade --check-smallupdate`
- Download update only: `sudo synoupgrade --fetch`

### Services, Settings & Health
- Service status: `synosystemctl status <unit>`
- DSM version: `cat /etc.defaults/VERSION`
- RAID status: `cat /proc/mdstat`
- Storage usage: `df -h`
- Package logs: `tail -n 60 /var/log/synopkg.log`

## Key Installed Packages (baseline)

`PlexMediaServer`, `EmbyServer`, `ChannelsDVR`, `Tailscale`, `SynologyDrive`, `SynologyPhotos`, `ActiveBackup`, `ActiveBackup-GSuite`, `ActiveBackup-Office365`, `CloudSync`, `SMBService`, `WebStation`, `QuickConnect`, `StorageManager`, `Node.js_v18/20/22/26`.

## Safety Guardrails

- Start with read-only inspection before changing anything.
- **Always confirm with the user** before:
  - Installing, upgrading, or uninstalling packages (`synopkg`)
  - Starting a DSM OS upgrade (`synoupgrade --start`) or rebooting the NAS
  - Changing SSH, firewall, Tailscale, SMB, or network settings
  - Deleting or moving files on `/volume1` or modifying RAID/storage pools
- Keep `/var/services/homes/dcichy` at `755` (never `777`) so OpenSSH `StrictModes` continues accepting key-based login.
