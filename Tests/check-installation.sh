#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:?Pass the absolute path of the extracted Glide.app}"
test -x "$app/Contents/MacOS/Glide"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/glide-check.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
iconutil -c iconset "$app/Contents/Resources/Glide.icns" -o "$tmp/actual.iconset"
mkdir "$tmp/reference.iconset"
for base in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ $scale == 2 ]]; then suffix="@2x"; fi
        size=$((base * scale))
        sips -z "$size" "$size" art/Glide.png --out "$tmp/reference.iconset/icon_${base}x${base}${suffix}.png" >/dev/null
    done
done
iconutil -c icns "$tmp/reference.iconset" -o "$tmp/reference.icns"
iconutil -c iconset "$tmp/reference.icns" -o "$tmp/expected.iconset"
swiftc -module-cache-path "${GLIDE_MODULE_CACHE:-$tmp/modules}" -parse-as-library \
    Sources/Glide/Composition/AppRegistration.swift Tests/CheckInstallation.swift -o "$tmp/check"
"$tmp/check" "$app" "$tmp/actual.iconset" "$tmp/expected.iconset"
test -x "$app/Contents/Frameworks/Sparkle.framework/Autoupdate"
test -x "$app/Contents/Frameworks/Sparkle.framework/Updater.app/Contents/MacOS/Updater"
otool -L "$app/Contents/MacOS/Glide" | grep -F '@rpath/Sparkle.framework/'
for flag in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
    [[ "$(plutil -extract "$flag" raw "$app/Contents/Info.plist")" == true ]]
done
