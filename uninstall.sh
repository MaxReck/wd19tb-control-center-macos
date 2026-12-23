#!/bin/bash
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Please run with sudo: sudo $0 [--purge]"
  exit 1
fi

PURGE="${1:-}"
TARGET_USER="${SUDO_USER:-$(stat -f '%Su' /dev/console 2>/dev/null || echo root)}"
PLIST="/Library/LaunchDaemons/com.local.wd19tb-powerbutton.plist"
BIN="/usr/local/bin/wd19tb-powerbutton"
SOCK="/var/run/wd19tb-powerbutton.sock"
APP_DST="/Applications/WD19TB Control Center.app"
CFG_DIR="/Library/Application Support/WD19TBControlCenter"

pkill -x WD19TBControlCenter 2>/dev/null || true
launchctl bootout system "$PLIST" 2>/dev/null || true
rm -f "$PLIST" "$BIN" "$SOCK"
rm -rf "$APP_DST"

if [[ "$TARGET_USER" != "root" ]]; then
  USER_HOME="$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)"
  if [[ -n "$USER_HOME" ]]; then
    rm -f "${USER_HOME}/Library/LaunchAgents/com.local.wd19tb-control-center.plist"
  fi
fi

if [[ "$PURGE" == "--purge" ]]; then
  rm -rf "$CFG_DIR" /var/log/wd19tb-powerbutton.log
  echo "Uninstalled WD19TB Control Center and purged config/logs."
else
  echo "Uninstalled WD19TB Control Center (kept ${CFG_DIR}; pass --purge to remove)."
fi
