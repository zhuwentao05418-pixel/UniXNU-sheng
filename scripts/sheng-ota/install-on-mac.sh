#!/usr/bin/env bash
# Install UniXNU-sheng OTA CLI tools and boot-healthy LaunchDaemon on macOS (Xiaomi Pad 6S Pro).
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "请使用 sudo 运行此脚本：sudo bash install-on-mac.sh" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LIBEXEC_DIR="/usr/local/libexec/sheng-ota"
BIN_DIR="/usr/local/bin"
DB_DIR="/private/var/db/sheng-ota"
PLIST_DST="/Library/LaunchDaemons/com.sheng.boot-healthy.plist"

mkdir -p "$LIBEXEC_DIR" "$BIN_DIR" "$DB_DIR"
chmod 755 "$LIBEXEC_DIR" "$BIN_DIR"
chmod 700 "$DB_DIR"

install -m 644 "$SCRIPT_DIR/bin/sheng-esp-lib.py" "$LIBEXEC_DIR/sheng-esp-lib.py"
install -m 755 "$SCRIPT_DIR/bin/sheng-update" "$LIBEXEC_DIR/sheng-update"
install -m 755 "$SCRIPT_DIR/bin/sheng-boot-switch" "$LIBEXEC_DIR/sheng-boot-switch"
install -m 755 "$SCRIPT_DIR/bin/sheng-boot-healthy" "$LIBEXEC_DIR/sheng-boot-healthy"

ln -sf "$LIBEXEC_DIR/sheng-update" "$BIN_DIR/sheng-update"
ln -sf "$LIBEXEC_DIR/sheng-boot-switch" "$BIN_DIR/sheng-boot-switch"

if [ ! -f "$DB_DIR/device.conf" ]; then
  cat > "$DB_DIR/device.conf" <<'EOF'
{
  "github_repo": "zhuwentao05418-pixel/UniXNU-sheng",
  "github_token": "",
  "mirror_prefix": "",
  "unique_chip_id": "",
  "strip_erhai_display_keys": false,
  "boot_healthy_delay_sec": 25
}
EOF
  chmod 600 "$DB_DIR/device.conf"
  echo "已生成默认配置: $DB_DIR/device.conf"
  echo ">>> 请把你的私有 8 位 unique_chip_id 填入 $DB_DIR/device.conf（不要公开）！"
fi

install -m 644 -o root -g wheel "$SCRIPT_DIR/launchd/com.sheng.boot-healthy.plist" "$PLIST_DST"
launchctl bootout system/com.sheng.boot-healthy 2>/dev/null || true
launchctl bootstrap system "$PLIST_DST"

echo "安装完成！可用命令："
echo "  sudo sheng-update status"
echo "  sudo sheng-update check"
echo "  sudo sheng-update apply --reboot"
echo "  sudo sheng-boot-switch next hyperos --reboot"
