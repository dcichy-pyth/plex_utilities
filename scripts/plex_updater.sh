#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SYNOCTL="$SCRIPT_DIR/synoctl.sh"
DEVICES_CONF="$SCRIPT_DIR/conestoga_devices.conf"

export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:$HOME/.local/bin:$HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin"

if [ -t 1 ]; then
  printf '\033]0;Plex Updater — Synology & Conestoga\007'
fi

pause_return() {
  echo ""
  read -r -p "Press Enter to return to menu..." _
}

confirm_action() {
  local prompt="$1"
  read -r -p "${prompt} [y/N]: " ans
  [[ "$ans" =~ ^[Yy]$ ]]
}

# ---------------------------------------------------------------------------
# Synology-DC Helpers
# ---------------------------------------------------------------------------

syno_plex_status() {
  echo "=== Synology-DC: Plex Media Server Status ==="
  "$SYNOCTL" exec '
    ver=$(synopkg version PlexMediaServer 2>/dev/null || echo "not installed")
    echo "Installed PlexMediaServer: $ver"
    echo ""
    echo "Checking DSM package updates..."
    synopkg checkupdateall 2>&1 || true
  ' || true
  echo ""
  echo "Live service status (via 1Password sudo):"
  "$SYNOCTL" sudo 'synopkg status PlexMediaServer' || true
}

syno_plex_update() {
  echo "=== Synology-DC: Update Plex Media Server ==="
  "$SYNOCTL" exec '
    echo "Current PlexMediaServer version: $(synopkg version PlexMediaServer 2>/dev/null || echo unknown)"
    synopkg checkupdateall 2>&1 || true
  ' || true
  echo ""
  if confirm_action "Upgrade PlexMediaServer on Synology-DC now?"; then
    "$SYNOCTL" sudo 'synopkg upgrade PlexMediaServer && synopkg status PlexMediaServer' || true
  else
    echo "Cancelled."
  fi
}

syno_plex_restart() {
  echo "=== Synology-DC: Restart Plex Media Server ==="
  if confirm_action "Restart PlexMediaServer on Synology-DC now?"; then
    "$SYNOCTL" sudo 'synopkg restart PlexMediaServer && synopkg status PlexMediaServer' || true
  else
    echo "Cancelled."
  fi
}

# ---------------------------------------------------------------------------
# Conestoga Device Helpers
# ---------------------------------------------------------------------------

list_conestoga_devices() {
  if [ ! -f "$DEVICES_CONF" ]; then
    echo "(No $DEVICES_CONF found)"
    return 1
  fi
  grep -v '^[[:space:]]*#' "$DEVICES_CONF" | grep -v '^[[:space:]]*$' || true
}

conestoga_check_one() {
  local name="$1" host="$2" user="$3" port="$4" method="$5" extra="$6"
  echo "------------------------------------------------------------"
  echo "Device: $name (${user}@${host}:${port}, method=${method})"
  echo "------------------------------------------------------------"

  local ssh_opts=(-o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new -i "$HOME/.ssh/id_ed25519" -o IdentitiesOnly=yes -p "$port")
  if ! ssh -o BatchMode=yes "${ssh_opts[@]}" "${user}@${host}" 'bash -s' <<'CHECK_EOF'
    echo "Host: $(hostname) | OS: $(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d "\"")"
    if command -v dpkg-query >/dev/null 2>&1 && dpkg-query -W -f='${Status}\n' plexmediaserver 2>/dev/null | grep -q "install ok installed"; then
      inst_ver="$(dpkg-query -W -f='${Version}' plexmediaserver)"
      svc_state="$(systemctl is-active plexmediaserver 2>/dev/null || echo unknown)"
      echo "Installed PlexMediaServer (deb/apt): ${inst_ver} (service: ${svc_state})"
      arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
      python3 - "$inst_ver" "$arch" <<'PYEOF' 2>/dev/null || true
import json, sys, urllib.request
inst, arch = sys.argv[1], sys.argv[2]
build_map = {"amd64": "linux-x86_64", "arm64": "linux-aarch64", "armhf": "linux-armv7neon"}
target_build = build_map.get(arch, "linux-x86_64")
req = urllib.request.Request("https://plex.tv/api/downloads/5.json", headers={"User-Agent": "PlexUpdater/1.0"})
with urllib.request.urlopen(req, timeout=8) as r:
    data = json.load(r)
linux = data.get("computer", {}).get("Linux", {})
latest = linux.get("version", "")
if latest:
    status = "UP TO DATE" if inst == latest else "UPDATE AVAILABLE"
    print(f"Latest official Plex (Linux/{arch}):  {latest}  [{status}]")
PYEOF
    fi
    if command -v docker >/dev/null 2>&1; then
      plex_c=$(docker ps -a --format '{{.Names}} | {{.Image}} | {{.Status}}' 2>/dev/null | grep -i plex || true)
      if [ -n "$plex_c" ]; then
        echo "Docker Plex:"
        echo "$plex_c"
      fi
    fi
    if command -v snap >/dev/null 2>&1 && snap list plexmediaserver >/dev/null 2>&1; then
      echo "Snap Plex:"
      snap list plexmediaserver
    fi
CHECK_EOF
  then
    echo ""
    echo "Note: Passwordless SSH to ${user}@${host} did not succeed."
    echo "      Update the SSH username in scripts/conestoga_devices.conf (option 7)"
    echo "      or install your SSH key with option 8 (ssh-copy-id)."
  fi
}

conestoga_check_all() {
  echo "=== Conestoga Devices: Plex Status ==="
  local found=0
  while IFS='|' read -r -u 3 name host user port method extra; do
    [ -z "${name:-}" ] && continue
    found=1
    conestoga_check_one "$name" "$host" "$user" "${port:-22}" "${method:-auto}" "${extra:-}"
  done 3< <(list_conestoga_devices)
  if [ "$found" -eq 0 ]; then
    echo "No Conestoga devices configured in $DEVICES_CONF"
  fi
}

conestoga_update_one() {
  local name="$1" host="$2" user="$3" port="$4" method="$5" extra="$6"
  echo "------------------------------------------------------------"
  echo "Updating Plex on: $name (${user}@${host}:${port}, method=${method})"
  echo "------------------------------------------------------------"

  if ! confirm_action "Run Plex update on ${name} (${user}@${host})?"; then
    echo "Skipped ${name}."
    return 0
  fi

  local remote_script b64
  IFS= read -r -d '' remote_script <<'REMOTE_EOF' || true
set -e
detect_method="$METHOD"
if [ "$detect_method" = "auto" ]; then
  if [ -n "$EXTRA" ] && [ -d "$EXTRA" ] && command -v docker >/dev/null 2>&1; then
    detect_method="docker"
  elif command -v dpkg-query >/dev/null 2>&1 && dpkg-query -W -f='${Status}\n' plexmediaserver 2>/dev/null | grep -q "install ok installed"; then
    detect_method="apt"
  elif command -v docker >/dev/null 2>&1 && docker ps -a --format '{{.Names}} {{.Image}}' 2>/dev/null | grep -qi plex; then
    detect_method="docker"
  elif command -v snap >/dev/null 2>&1 && snap list plexmediaserver >/dev/null 2>&1; then
    detect_method="snap"
  else
    echo "Could not auto-detect Plex installation method on $(hostname)."
    exit 1
  fi
fi

echo "Using update method: $detect_method"
case "$detect_method" in
  apt)
    before_ver="$(dpkg-query -W -f='${Version}' plexmediaserver 2>/dev/null || echo unknown)"
    echo "Before: $before_ver"
    if grep -rqi "downloads.plex.tv" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
      sudo apt-get update
      sudo apt-get install -y --only-upgrade plexmediaserver
    else
      arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
      read -r latest_ver deb_url < <(python3 - "$arch" <<'PYEOF'
import json, sys, urllib.request
arch = sys.argv[1]
build_map = {"amd64": "linux-x86_64", "arm64": "linux-aarch64", "armhf": "linux-armv7neon"}
target_build = build_map.get(arch, "linux-x86_64")
req = urllib.request.Request("https://plex.tv/api/downloads/5.json", headers={"User-Agent": "PlexUpdater/1.0"})
with urllib.request.urlopen(req, timeout=15) as r:
    data = json.load(r)
linux = data.get("computer", {}).get("Linux", {})
ver = linux.get("version", "")
url = ""
for rel in linux.get("releases", []):
    if rel.get("distro") == "debian" and rel.get("build") == target_build:
        url = rel.get("url", "")
        break
print(ver, url)
PYEOF
      )
      echo "Latest official Plex: ${latest_ver:-unknown}"
      if [ -z "${deb_url:-}" ]; then
        echo "Could not find official Debian .deb download URL for architecture $arch."
        exit 1
      fi
      if [ "$before_ver" = "$latest_ver" ]; then
        echo "Plex Media Server is already up to date ($before_ver)."
      else
        tmp_deb="/tmp/plexmediaserver_${latest_ver}.deb"
        echo "Downloading $deb_url ..."
        curl -fL "$deb_url" -o "$tmp_deb"
        sudo apt-get install -y "$tmp_deb"
        rm -f "$tmp_deb"
      fi
    fi
    sudo systemctl status plexmediaserver --no-pager -l | head -n 12 || true
    echo "After:  $(dpkg-query -W -f='${Version}' plexmediaserver 2>/dev/null || echo unknown)"
    ;;
  docker)
    if [ -n "$EXTRA" ] && [ -d "$EXTRA" ]; then
      cd "$EXTRA"
      docker compose pull && docker compose up -d
    else
      cname=$(docker ps -a --format '{{.Names}}' | grep -i plex | head -n 1)
      cdir=$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$cname" 2>/dev/null || true)
      if [ -n "$cdir" ] && [ -d "$cdir" ]; then
        echo "Detected compose dir: $cdir"
        cd "$cdir"
        docker compose pull && docker compose up -d
      else
        echo "Detected standalone Plex container '$cname'. Set compose dir in conestoga_devices.conf EXTRA column or update image manually."
        exit 1
      fi
    fi
    ;;
  snap)
    sudo snap refresh plexmediaserver
    snap list plexmediaserver
    ;;
  *)
    echo "Unsupported method: $detect_method"
    exit 1
    ;;
esac
REMOTE_EOF
  b64="$(printf '%s\n' "$remote_script" | base64 | tr -d '\r\n')"

  ssh -t -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new -i "$HOME/.ssh/id_ed25519" -o IdentitiesOnly=yes -p "$port" "${user}@${host}" \
    "umask 077; f=/tmp/plex_upd_\$\$.sh; echo '${b64}' | base64 -d > \$f && METHOD='${method}' EXTRA='${extra}' bash \$f; rc=\$?; rm -f \$f; exit \$rc"
}

conestoga_update_all() {
  echo "=== Conestoga Devices: Update Plex ==="
  local found=0
  while IFS='|' read -r -u 3 name host user port method extra; do
    [ -z "${name:-}" ] && continue
    found=1
    conestoga_update_one "$name" "$host" "$user" "${port:-22}" "${method:-auto}" "${extra:-}" || true
  done 3< <(list_conestoga_devices)
  if [ "$found" -eq 0 ]; then
    echo "No Conestoga devices configured in $DEVICES_CONF"
  fi
}

conestoga_setup_ssh_key() {
  echo "=== Install SSH Key on a Conestoga Device ==="
  echo "Current configured devices:"
  list_conestoga_devices
  echo ""
  read -r -p "Target host/IP (default 100.69.166.71): " host
  host="${host:-100.69.166.71}"
  read -r -p "SSH username on $host: " user
  if [ -z "$user" ]; then
    echo "Cancelled."
    return 0
  fi
  read -r -p "SSH port (default 22): " port
  port="${port:-22}"
  ssh-copy-id -i "$HOME/.ssh/id_ed25519.pub" -p "$port" "${user}@${host}" || true
}

edit_conestoga_config() {
  "${EDITOR:-nano}" "$DEVICES_CONF"
}

# ---------------------------------------------------------------------------
# CLI dispatch or Interactive Menu
# ---------------------------------------------------------------------------

if [ $# -gt 0 ]; then
  case "$1" in
    status)
      syno_plex_status
      echo ""
      conestoga_check_all
      exit 0
      ;;
    synology-status) syno_plex_status; exit 0 ;;
    synology-update) syno_plex_update; exit 0 ;;
    conestoga-status) conestoga_check_all; exit 0 ;;
    conestoga-update) conestoga_update_all; exit 0 ;;
    --help|-h|help)
      echo "Usage: ./scripts/plex_updater.sh [status|synology-status|synology-update|conestoga-status|conestoga-update]"
      exit 0
      ;;
  esac
fi

while true; do
  clear
  echo "============================================================"
  echo "  Plex Updater — Synology-DC & Conestoga Devices"
  echo "============================================================"
  echo "  SYNOLOGY-DC (NAS)"
  echo "    1) Check Synology Plex Version & Updates"
  echo "    2) Update Plex Media Server on Synology-DC"
  echo "    3) Restart Plex Media Server on Synology-DC"
  echo "    4) Synology NAS Full Status & Storage"
  echo ""
  echo "  CONESTOGA DEVICES (scripts/conestoga_devices.conf)"
  echo "    5) Check Plex Status on Conestoga Devices"
  echo "    6) Update Plex on Conestoga Devices"
  echo "    7) Edit Conestoga Devices Config"
  echo "    8) Set Up Passwordless SSH Key for a Conestoga Device"
  echo ""
  echo "  ALL DEVICES"
  echo "    9) Check Plex Status Everywhere (Synology + Conestoga)"
  echo "    q) Quit"
  echo "============================================================"
  read -r -p "Select an option [1-9, q]: " choice
  echo ""

  case "$choice" in
    1) syno_plex_status; pause_return ;;
    2) syno_plex_update; pause_return ;;
    3) syno_plex_restart; pause_return ;;
    4) "$SYNOCTL" status || true; pause_return ;;
    5) conestoga_check_all; pause_return ;;
    6) conestoga_update_all; pause_return ;;
    7) edit_conestoga_config ;;
    8) conestoga_setup_ssh_key; pause_return ;;
    9) syno_plex_status; echo ""; conestoga_check_all; pause_return ;;
    q|Q) exit 0 ;;
    *) echo "Invalid choice: $choice"; sleep 1 ;;
  esac
done
