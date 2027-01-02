#!/usr/bin/env bash
# Install ShengStatus.app to /Applications, configure scoped sudoers for 1-click OTA,
# and register user LaunchAgent for auto-start at login.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_SRC="${1:-$SCRIPT_DIR/dist/ShengStatus.app}"

if [ ! -d "$APP_SRC" ]; then
  echo "未找到 ShengStatus.app（路径：$APP_SRC）。请先运行 bash build-app.sh 或解压 Release 中的 ShengStatus.app.zip。" >&2
  exit 1
fi

USER_NAME="${SUDO_USER:-$USER}"
USER_HOME="$(eval echo "~$USER_NAME")"

echo "安装 ShengStatus.app 到 /Applications/ShengStatus.app ..."
sudo rm -rf /Applications/ShengStatus.app
sudo cp -R "$APP_SRC" /Applications/ShengStatus.app
sudo chown -R root:admin /Applications/ShengStatus.app

# Narrow sudoers rule limited ONLY to sheng-update and sheng-boot-switch for seamless 1-click UI actions
SUDOERS_TMP="$(mktemp)"
cat > "$SUDOERS_TMP" <<EOF
# Allow ShengStatus menu bar app to invoke OTA updater and boot-switch without repeated prompts
$USER_NAME ALL=(root) NOPASSWD: /usr/local/bin/sheng-update, /usr/local/bin/sheng-boot-switch
EOF
sudo visudo -cf "$SUDOERS_TMP"
sudo install -m 440 -o root -g wheel "$SUDOERS_TMP" /etc/sudoers.d/sheng-ota
rm -f "$SUDOERS_TMP"

# Register per-user LaunchAgent for auto-start at login
AGENT_DIR="$USER_HOME/Library/LaunchAgents"
AGENT_PLIST="$AGENT_DIR/com.sheng.status.plist"
mkdir -p "$AGENT_DIR"
cat > "$AGENT_PLIST" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.sheng.status</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Applications/ShengStatus.app/Contents/MacOS/ShengStatus</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u "$USER_NAME")/com.sheng.status" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u "$USER_NAME")" "$AGENT_PLIST"

echo "安装完成！ShengStatus 已启动并加入开机自启。"
