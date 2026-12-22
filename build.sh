#!/bin/bash
# 构建 FanGuard.app
set -euo pipefail
cd "$(dirname "$0")"

APP="build/FanGuard.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ 编译 fanctl..."
clang -O2 -mmacosx-version-min=13.0 -framework IOKit -framework CoreFoundation -o build/fanctl fanctl.c

echo "→ 编译 Swift..."
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 -framework Cocoa \
    -o "$APP/Contents/MacOS/FanGuard" main.swift

cp build/fanctl "$APP/Contents/Resources/fanctl"
chmod 755 "$APP/Contents/Resources/fanctl"
cp fan-daemon.sh install-fan-helper.sh uninstall-fan-helper.sh com.local.diskguard.fan.plist "$APP/Contents/Resources/"
chmod 755 "$APP/Contents/Resources/fan-daemon.sh" "$APP/Contents/Resources/install-fan-helper.sh" "$APP/Contents/Resources/uninstall-fan-helper.sh"
chmod 644 "$APP/Contents/Resources/com.local.diskguard.fan.plist"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --deep -s - "$APP" >/dev/null 2>&1 || true

echo "✓ 已生成 $APP"
echo "  运行：open \"$APP\""
echo "  自检：\"$APP/Contents/MacOS/FanGuard\" --dump"
