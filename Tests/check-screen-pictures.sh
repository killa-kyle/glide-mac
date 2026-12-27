#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d "${TMPDIR:-/tmp}/glide-pictures.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
swiftc -module-cache-path "${GLIDE_MODULE_CACHE:-$stage/modules}" -parse-as-library \
    Sources/Glide/Domain/Screen/ScreenPictureChoice.swift Tests/ScreenPictureChoiceCheck.swift -o "$stage/check"
"$stage/check"
