#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d "${TMPDIR:-/tmp}/glide-feedback.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
swiftc -swift-version 5 -module-cache-path "${GLIDE_MODULE_CACHE:-$stage/modules}" -parse-as-library \
    Sources/Glide/Application/Agent/TaskFeedback.swift Sources/Glide/Application/Agent/TaskLatency.swift \
    Sources/Glide/Application/Agent/GlideActivity.swift Tests/TaskFeedbackCheck.swift -o "$stage/check"
"$stage/check"
