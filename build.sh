#!/bin/zsh
# Builds NotchCrab.app next to this script.
set -euo pipefail
cd "$(dirname "$0")"

APP="NotchCrab.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -swift-version 5 -O main.swift -o "$APP/Contents/MacOS/NotchCrab"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>NotchCrab</string>
    <key>CFBundleIdentifier</key><string>local.notchcrab</string>
    <key>CFBundleName</key><string>NotchCrab</string>
    <key>CFBundleDisplayName</key><string>NotchCrab</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $PWD/$APP"
