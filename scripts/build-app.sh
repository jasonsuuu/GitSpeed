#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
if [ "$CONFIG" = "debug" ]; then
  swift build
  BIN=".build/debug/GitSpeed"
else
  swift build -c release
  BIN=".build/release/GitSpeed"
fi

APP="dist/GitSpeed.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/GitSpeed"
cp "scripts/Info.plist" "$APP/Contents/Info.plist"

if [ -f "scripts/AppIcon.icns" ]; then
  cp "scripts/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "已生成 $APP"
echo "运行：open \"$APP\""
