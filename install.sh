#!/bin/bash
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Please run with sudo: sudo $0"
  exit 1
fi

DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET_USER="${SUDO_USER:-$(stat -f '%Su' /dev/console 2>/dev/null || echo root)}"
TARGET_GROUP="staff"

BIN="/usr/local/bin/wd19tb-powerbutton"
PLIST="/Library/LaunchDaemons/com.local.wd19tb-powerbutton.plist"
CFG_DIR="/Library/Application Support/WD19TBControlCenter"
CFG_FILE="${CFG_DIR}/config.json"
APP_SRC="${DIR}/build/WD19TB Control Center.app"
APP_DST="/Applications/WD19TB Control Center.app"

# Build daemon (Make is incremental and recompiles whenever sources change)
echo "==> Building v2 daemon..."
make -C "$DIR" daemon

# Build app bundle if not already compiled (run as invoking user so SwiftPM caches stay user-owned)
if [[ ! -d "$APP_SRC" ]]; then
  echo "==> Building WD19TB Control Center.app..."
  if [[ "$TARGET_USER" != "root" ]]; then
    sudo -u "$TARGET_USER" "$DIR/scripts/build-app.sh"
  else
    "$DIR/scripts/build-app.sh"
  fi
fi

# 1. Install v2 daemon binary
mkdir -p /usr/local/bin
install -m 755 -o root -g wheel "$DIR/daemon/wd19tb-powerbutton" "$BIN"

# 2. Initialize shared config.json (writable by invoking user so Control Center saves without sudo)
mkdir -p "$CFG_DIR"
chown "${TARGET_USER}:${TARGET_GROUP}" "$CFG_DIR"
chmod 775 "$CFG_DIR"

if [[ ! -f "$CFG_FILE" ]]; then
  cat > "$CFG_FILE" <<'EOF'
{
  "version": 1,
  "button": {
    "enabled": true,
    "short_press_awake": "lock_and_display_sleep",
    "short_press_asleep": "wake_displays",
    "double_press_enabled": false,
    "double_press_action": "toggle_mute",
    "double_press_window_ms": 380,
    "long_press_enabled": true,
    "long_press_action": "system_sleep",
    "long_press_ms": 1200,
    "cooldown_ms": 500,
    "custom_commands": {
      "short_press_awake": "",
      "short_press_asleep": "",
      "double_press": "",
      "long_press": ""
    },
    "custom_shortcuts": {
      "short_press_awake": "",
      "short_press_asleep": "",
      "double_press": "",
      "long_press": ""
    }
  },
  "automations": {
    "auto_audio_switch": false,
    "dock_audio_output_uid": "",
    "dock_audio_input_uid": "",
    "undock_audio_output_uid": "",
    "undock_audio_input_uid": "",
    "auto_caffeine_when_docked": false,
    "auto_disable_wifi_on_dock_ethernet": false,
    "on_dock_shortcut": "",
    "on_undock_shortcut": "",
    "on_dock_command": "",
    "on_undock_command": "",
    "show_wattage_in_menu_bar": true
  }
}
EOF
fi
chown "${TARGET_USER}:${TARGET_GROUP}" "$CFG_FILE"
chmod 664 "$CFG_FILE"

# 3. Install & start root LaunchDaemon (config-driven + Unix socket IPC)
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.local.wd19tb-powerbutton</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/local/bin/wd19tb-powerbutton</string>
        <string>--config</string>
        <string>${CFG_FILE}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>/var/log/wd19tb-powerbutton.log</string>
    <key>StandardErrorPath</key>
    <string>/var/log/wd19tb-powerbutton.log</string>
</dict>
</plist>
EOF

chown root:wheel "$PLIST"
chmod 644 "$PLIST"

launchctl bootout system "$PLIST" 2>/dev/null || true
launchctl enable system/com.local.wd19tb-powerbutton 2>/dev/null || true
launchctl bootstrap system "$PLIST"

# 4. Install WD19TB Control Center.app into /Applications
if [[ -d "$APP_SRC" ]]; then
  pkill -x WD19TBControlCenter 2>/dev/null || true
  rm -rf "$APP_DST"
  ditto "$APP_SRC" "$APP_DST"
  chown -R "${TARGET_USER}:${TARGET_GROUP}" "$APP_DST"
fi

echo ""
echo "Installed WD19TB Control Center v2!"
echo "  Daemon:  com.local.wd19tb-powerbutton (logs: /var/log/wd19tb-powerbutton.log)"
echo "  Socket:  /var/run/wd19tb-powerbutton.sock"
echo "  Config:  ${CFG_FILE}"
echo "  App:     ${APP_DST}"
echo ""
echo "Launch the app with:"
echo "  open \"${APP_DST}\""
