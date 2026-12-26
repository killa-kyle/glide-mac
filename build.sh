#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${GLIDE_OUTPUT:-$PWD/.build}"
cache="${GLIDE_MODULE_CACHE:-$out/modules}"
app="$out/Glide.app"
if [[ ! -d Packages/GlideKit/Sources/GlideKit ]]; then
    echo 'Fetch GlideKit with git submodule update --init' >&2
    exit 1
fi
mkdir -p "$out/tmp" "$cache"
export TMPDIR="$out/tmp"
stage=$(mktemp -d "$out/tmp/glide.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Glide.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
icons="$stage/Glide.iconset"
mkdir "$icons"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" art/Glide.png --out "$icons/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size*2))" "$((size*2))" art/Glide.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$bundle/Contents/Resources/Glide.icns"
cp art/draft.html "$bundle/Contents/Resources/"
cp Info.plist "$bundle/Contents/"
# The live regression app must never share the distribution app's privacy identity.
if [[ "${GLIDE_SIGNING_MODE:-development}" == suite ]]; then
    : "${SIGN_IDENTITY:?Suite builds require an Apple Development identity}"
    info="$bundle/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string org.glideapp.mac.development "$info"
    plutil -replace CFBundleName -string "Glide Development" "$info"
    plutil -replace CFBundleDisplayName -string "Glide Development" "$info"
fi
sparkle="$stage/sparkle"
bash scripts/sparkle.sh "$sparkle"
framework="$bundle/Contents/Frameworks/Sparkle.framework"
mkdir -p "$bundle/Contents/Frameworks"
ditto "$sparkle/Sparkle.framework" "$framework"
cp "$sparkle/LICENSE" "$bundle/Contents/Resources/Sparkle-LICENSE.txt"
core="$framework/Versions/B"
for part in Headers PrivateHeaders Modules; do
    rm -rf "$framework/$part" "$core/$part"
done
for component in "$core"/XPCServices/*.xpc "$core/Autoupdate" "$core/Updater.app" "$framework"; do
    codesign --force --options runtime --preserve-metadata=entitlements --sign "${SIGN_IDENTITY:--}" "$component"
done
sources=()
# Optional local validation only. Release builds contain no diagnostic entry point.
if [[ -n "${GLIDE_VOICE_CHECKS:-}" && "${GLIDE_DEBUG_BUILD:-0}" == 1 ]]; then
    sources+=(-D GLIDE_VOICE_CHECKS "$GLIDE_VOICE_CHECKS")
fi
while IFS= read -r -d '' src; do sources+=("$src"); done < <(find Sources Packages/GlideKit/Sources -name '*.swift' -print0)
bin="$bundle/Contents/MacOS/Glide"
optimization=-O
if [[ "${GLIDE_DEBUG_BUILD:-0}" == 1 ]]; then optimization=-Onone; fi
swiftc -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -j 3 "$optimization" -swift-version 5 -module-cache-path "$cache" -target arm64-apple-macosx15.0 \
    -file-prefix-map "$PWD"=. -parse-as-library "${sources[@]}" -o "$bin"
strip -x "$bin"
case "${GLIDE_SIGNING_MODE:-development}" in
  archive)
    codesign --force --options runtime --entitlements Glide.entitlements --sign "${SIGN_IDENTITY:?Missing archive identity}" "$bundle" ;;
  development|suite)
    codesign --force --entitlements Glide.entitlements --sign "${SIGN_IDENTITY:--}" "$bundle" ;;
  *) echo "Unknown signing mode" >&2; exit 1 ;;
esac
codesign --verify --strict "$bundle"
if [[ -e "$app" ]]; then
    echo 'Choose an empty GLIDE_OUTPUT folder to preserve the prior build.' >&2
    exit 1
fi
mv "$bundle" "$app"
echo "$app"
