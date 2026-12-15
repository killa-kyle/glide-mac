#!/bin/bash
set -euo pipefail
helper="$1/Contents/Helpers/Glide Practice.app"
mkdir -p "$helper/Contents/MacOS"
cat > "$helper/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Glide Practice</string>
<key>CFBundleIdentifier</key><string>org.glideapp.practice</string>
<key>CFBundleExecutable</key><string>Studio</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
swiftc -module-cache-path "$2" Practice/main.swift -o "$helper/Contents/MacOS/Studio"
codesign --force --sign "$3" "$helper"
