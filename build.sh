#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
base="${GLIDE_BUILD_DIR:-$PWD/.build}"
app="$base/Glide.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$base/tmp"
export TMPDIR="$base/tmp"
icons="$base/Glide.iconset"
mkdir -p "$icons"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" docs/icon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size*2))" "$((size*2))" docs/icon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/Glide.icns"
cp Info.plist "$app/Contents/"
cp docs/command.wav "$app/Contents/Resources/"
bash Practice/build.sh "$app" "$base/modules" "${SIGN_IDENTITY:--}"
swiftc -swift-version 5 -module-cache-path "$base/modules" -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/Glide"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "$app"
