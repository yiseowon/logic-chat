#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
binary_dir=$(swift build -c release --show-bin-path)
app="$PWD/build/Logic Chat.app"
mkdir -p "$app/Contents/MacOS"
cp "$binary_dir/LogicChat" "$app/Contents/MacOS/LogicChat"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>LogicChat</string>
    <key>CFBundleIdentifier</key><string>org.harmony.LogicChat</string>
    <key>CFBundleName</key><string>Logic Chat</string>
    <key>CFBundleDisplayName</key><string>Logic Chat</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$app"
printf '%s\n' "$app"
