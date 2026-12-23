#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
build="${BUILD_ROOT:-$PWD/.build}"
mkdir -p "$build"
export CLANG_MODULE_CACHE_PATH="$build/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
options=(--scratch-path "$build/swift" --cache-path "$build/cache" -c release -debug-info-format none)
if [ "${1:-}" = "test" ]; then
    swift test "${options[@]}"
    exit
fi
"$PWD/Scripts/prepare-tools.sh" "$build/tools"
mkdir -p "$build/DropForge.iconset"
iconScript="$PWD/Scripts/Icon.swift"
(cd "$build" && swift -swift-version 6 "$iconScript" && iconutil -c icns DropForge.iconset -o DropForge.icns)
swift build "${options[@]}"
bin=$(swift build "${options[@]}" --show-bin-path)
dest="${APP_PATH:-$build/DropForge.app}"
mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources"
install -m 755 "$bin/DropForge" "$dest/Contents/MacOS/DropForge"
mkdir -p "$dest/Contents/Helpers"
install -m 755 "$bin/ForgeWorker" "$build/tools/7zz" "$build/tools/cwebp" "$dest/Contents/Helpers/"
for tool in ForgeWorker 7zz cwebp; do
    codesign --force --sign - --timestamp=none "$dest/Contents/Helpers/$tool"
done
cp -R Plugins "$dest/Contents/Resources/"
cp Vendor/*.txt Vendor/theme1.xml "$dest/Contents/Resources/"
cp LICENSE "$dest/Contents/Resources/DropForge-LICENSE.txt"
cp Info.plist "$dest/Contents/Info.plist"
cp "$build/DropForge.icns" "$dest/Contents/Resources/"
codesign --force --sign - --timestamp=none "$dest"
codesign --verify --strict --verbose=2 "$dest"
echo "$dest"
