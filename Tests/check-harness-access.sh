#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d "${TMPDIR:-/tmp}/glide-access.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/AccessCheck.app/Contents"
mkdir -p "$bundle/MacOS"
printf '%s' "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>test.glide.$(uuidgen)</string><key>CFBundleExecutable</key><string>Probe</string></dict></plist>" > "$bundle/Info.plist"
swiftc -module-cache-path "${GLIDE_MODULE_CACHE:-$stage/modules}" Tests/HarnessAccessCheck.swift Packages/GlideKit/Sources/GlideKit/Mac/HarnessAccess.swift Packages/GlideKit/Sources/GlideKit/Mac/CredentialApps.swift -o "$bundle/MacOS/Probe"
"$bundle/MacOS/Probe"
