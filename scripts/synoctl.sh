#!/usr/bin/env bash
set -euo pipefail

DEFAULT_OP_REF="op://ITJW/synology-dc-home.direct.quickconnect.to/password"
KEYCHAIN_SERVICE="synology-dc-op-sa-token"
SSH_HOST="${SYNO_SSH_HOST:-synology}"
SYNO_PATH="/usr/local/bin:/usr/syno/bin:/usr/syno/sbin:/usr/sbin:/sbin:/usr/bin:/bin:\$PATH"

usage() {
  cat <<'EOF'
Usage: ./scripts/synoctl.sh <command> [args...]

Commands:
  status        DSM version, uptime, CPU/memory, disk space, RAID health
  packages      Installed DSM packages and versions
  updates       Check for DSM package updates (synopkg checkupdateall)
  logs          Recent system/service log summary (dmesg tail)
  exec <cmd>    Run a non-sudo command on Synology-DC with full DSM PATH
  sudo <cmd>    Run a sudo command on Synology-DC via 1Password CLI (op)
  set-token     Store 1Password Service Account token in macOS Keychain
EOF
}

find_op() {
  if command -v op >/dev/null 2>&1; then
    command -v op
    return 0
  fi
  for candidate in /opt/homebrew/bin/op /usr/local/bin/op; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  echo "1Password CLI (op) not found. Install it on macOS with: brew install --cask 1password-cli" >&2
  return 1
}

get_sa_token() {
  if [[ -n "${OP_SERVICE_ACCOUNT_TOKEN:-}" ]]; then
    printf '%s' "$OP_SERVICE_ACCOUNT_TOKEN"
    return 0
  fi
  if [[ "$(uname -s)" == "Darwin" ]] && command -v security >/dev/null 2>&1; then
    security find-generic-password -a "${USER}" -s "${KEYCHAIN_SERVICE}" -w 2>/dev/null || true
    return 0
  fi
  return 0
}

encode_script() {
  local script="$1"
  local full
  full="$(printf 'export PATH=%s\n%s' "$SYNO_PATH" "$script")"
  printf '%s' "$full" | base64 | tr -d '\r\n'
}

invoke_syno() {
  local script="$1"
  local b64
  b64="$(encode_script "$script")"
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$SSH_HOST" "echo ${b64} | base64 -d | sh"
}

invoke_syno_sudo() {
  local script="$1"
  local op_bin op_ref sa_token pw b64 remote_cmd
  op_bin="$(find_op)"
  op_ref="${SYNO_OP_REF:-$DEFAULT_OP_REF}"
  sa_token="$(get_sa_token)"

  if [[ -n "$sa_token" ]]; then
    pw="$(OP_SERVICE_ACCOUNT_TOKEN="$sa_token" OP_BIOMETRIC_UNLOCK_ENABLED=false "$op_bin" read --no-newline "$op_ref")"
  else
    pw="$("$op_bin" read --no-newline "$op_ref")"
  fi

  if [[ -z "$pw" ]]; then
    echo "Failed to read Synology sudo password from 1Password (${op_ref})." >&2
    return 1
  fi

  b64="$(encode_script "$script")"
  remote_cmd="tr -d '\r' | sudo -S -p '' sh -c 'umask 077; f=/tmp/syno_sudo_\$\$.sh; echo ${b64} | base64 -d > \$f && sh \$f </dev/null; rc=\$?; rm -f \$f; exit \$rc'"
  printf '%s\n' "$pw" | ssh -T -o BatchMode=yes -o ConnectTimeout=10 "$SSH_HOST" "$remote_cmd"
}

cmd="${1:-status}"
shift || true

case "$cmd" in
  status)
    invoke_syno '
echo "=== SYSTEM ==="
printf "Host: %s | Model: %s\n" "$(hostname)" "$(cat /proc/sys/kernel/syno_hw_version 2>/dev/null || echo unknown)"
grep -E "^(productversion|buildnumber|smallfixnumber)=" /etc.defaults/VERSION 2>/dev/null
uptime
free -h

echo ""
echo "=== STORAGE ==="
df -h | grep -E "^Filesystem|/dev/md0|/volume[0-9]" || df -h

echo ""
echo "=== RAID (/proc/mdstat) ==="
cat /proc/mdstat 2>/dev/null | head -n 25
'
    ;;
  packages)
    invoke_syno '
echo "=== INSTALLED PACKAGES & VERSIONS ==="
for pkg in $(synopkg list --name | sort); do
  ver=$(synopkg version "$pkg" 2>/dev/null || echo "-")
  printf "%-28s %s\n" "$pkg" "$ver"
done
echo ""
echo "(Note: live start/stop status via synopkg status <pkg> requires sudo on DSM 7.4)"
'
    ;;
  updates)
    invoke_syno '
echo "=== AVAILABLE DSM PACKAGE UPDATES ==="
synopkg checkupdateall 2>&1 || true
'
    ;;
  logs)
    invoke_syno '
echo "=== SYSTEM / SERVICE SUMMARY ==="
echo "Note: /var/log/synopkg.log requires sudo on DSM 7. Showing readable dmesg tail:"
dmesg | tail -n 30 2>&1 || true
'
    ;;
  exec)
    if [[ $# -eq 0 ]]; then
      echo "Usage: ./scripts/synoctl.sh exec <command>" >&2
      exit 1
    fi
    invoke_syno "$*"
    ;;
  sudo)
    if [[ $# -eq 0 ]]; then
      echo "Usage: ./scripts/synoctl.sh sudo <command>" >&2
      exit 1
    fi
    invoke_syno_sudo "$*"
    ;;
  set-token)
    if [[ "$(uname -s)" != "Darwin" ]]; then
      echo "set-token uses macOS Keychain and is only supported on macOS." >&2
      exit 1
    fi
    if [[ -t 0 ]]; then
      read -r -s -p "Paste 1Password Service Account token (ops_...): " token
      echo ""
    else
      IFS= read -r token
    fi
    token="${token%$'\r'}"
    if [[ -z "$token" ]]; then
      echo "No token provided." >&2
      exit 1
    fi
    security add-generic-password -a "${USER}" -s "${KEYCHAIN_SERVICE}" -w "${token}" -U
    echo "Saved 1Password Service Account token to macOS Keychain (service: ${KEYCHAIN_SERVICE})."
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    echo "Unknown command: $cmd" >&2
    usage >&2
    exit 1
    ;;
esac
