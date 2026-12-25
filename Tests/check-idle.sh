#!/bin/bash
# Fast macOS UI loop. Pass --watch to retest only when either Swift file changes.
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d "${TMPDIR:-/tmp}/glide-idle.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
files=(Tests/HarnessIdleCheck.swift Packages/GlideKit/Sources/GlideKit/Mac/HarnessBar.swift Packages/GlideKit/Sources/GlideKit/UI/GlideVoiceControls.swift)
run() {
    swiftc -module-cache-path "${GLIDE_MODULE_CACHE:-$stage/modules}" "${files[@]}" -o "$stage/check" && "$stage/check"
}
if [[ ${1:-} != --watch ]]; then run; exit; fi
last=""
while true; do
    current=$(shasum "${files[@]}")
    if [[ "$last" != "$current" ]]; then
        last="$current"
        run || echo "Check failed. Waiting for an edit." >&2
    fi
    sleep 1
done
