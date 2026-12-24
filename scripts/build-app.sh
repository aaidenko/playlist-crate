#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$root/.build/module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$CLANG_MODULE_CACHE_PATH}"

swift build -c release "$@"
binary_dir="$(swift build -c release --show-bin-path "$@")"
app="$root/dist/Playlist Crate.app"
mkdir -p "$app/Contents/MacOS"
install -m 755 "$binary_dir/PlaylistCrate" "$app/Contents/MacOS/PlaylistCrate"
cp scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s\n' "$app"
