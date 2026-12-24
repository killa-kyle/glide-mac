#!/bin/bash
# Extract a verified release into a dedicated, disposable build directory.
set -euo pipefail
dest="${1:?Missing staging directory}"
version=2.11.1
sha=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
mkdir -p "$dest"
archive="${GLIDE_SPARKLE_ARCHIVE:-$dest/Sparkle.tar.xz}"
if [[ ! -f "$archive" ]]; then
    curl --fail --silent --show-error --location --proto '=https' --retry 2 --max-time 90 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" \
        -o "$dest/download"
    mv "$dest/download" "$archive"
fi
[[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" == "$sha" ]] || { echo "Sparkle checksum failed" >&2; exit 1; }
tar -xf "$archive" -C "$dest" Sparkle.framework LICENSE bin/sign_update bin/generate_keys
