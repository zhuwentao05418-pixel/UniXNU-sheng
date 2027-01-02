#!/usr/bin/env bash
# Compile and bundle ShengStatus.app (arm64 native SwiftUI menu bar companion).
# Works both on the Xiaomi Pad 6S Pro macOS (with Xcode CLT) and on GitHub Actions macos-26 runners.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$SCRIPT_DIR/dist"

while [ $# -gt 0 ]; do
  case "$1" in
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

mkdir -p "$OUT_DIR"
cd "$SCRIPT_DIR"

swift build -c release --arch arm64
BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/ShengStatus"
[ -x "$BIN_PATH" ] || { echo "Built binary not found at $BIN_PATH" >&2; exit 1; }

APP_DIR="$OUT_DIR/ShengStatus.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/ShengStatus"
cp "$SCRIPT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
chmod 755 "$APP_DIR/Contents/MacOS/ShengStatus"

# Ad-hoc sign so macOS Gatekeeper / local launch runs cleanly
if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_DIR"
fi

echo "OK: Built $APP_DIR"
