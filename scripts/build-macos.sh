#!/bin/bash
# Build in a fresh staging directory. No network, installation or service changes.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-$PWD/dist}"
mode="${2:-universal}"
mkdir -p "$out"
stage="$(mktemp -d "$out/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/AI安全启动器.app"
cache="${SWIFT_MODULE_CACHE_PATH:-$stage/cache}"
mkdir -p "$cache" "$app/Contents/MacOS" "$app/Contents/Resources"
cp app/Info.plist "$app/Contents/"
minos=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" app/Info.plist)
case "$mode" in
    native) archs=("$(uname -m)") ;;
    universal) archs=(arm64 x86_64) ;;
    *) echo "Expected native or universal" >&2; exit 2 ;;
esac
inputs=()
for cpu in "${archs[@]}"; do
    echo "Building $cpu for macOS $minos+"
    swiftc -O -parse-as-library -module-cache-path "$cache" -target "$cpu-apple-macos$minos" \
        app/main.swift -o "$stage/$cpu" -framework SwiftUI -framework AppKit
    inputs+=("$stage/$cpu")
done
exe="$app/Contents/MacOS/ClaudeSwitcher"
if [[ "$mode" == universal ]]; then
    lipo -create "${inputs[@]}" -output "$exe"
else
    cp "${inputs[0]}" "$exe"
fi
lipo "$exe" -verify_arch "${archs[@]}"
icons="$stage/AppIcon.iconset"
mkdir "$icons"
for s in 16 32 128 256 512; do
    sips -z "$s" "$s" assets/icon-2048.png --out "$icons/icon_${s}x${s}.png" >/dev/null
    sips -z $((2*s)) $((2*s)) assets/icon-2048.png --out "$icons/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
codesign --verify --all-architectures --strict "$app"
target="$out/AI安全启动器.app"
if [[ -e "$target" ]]; then
    [[ ! -L "$target" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist")" == local.claude-switcher ]] || exit 1
    mv "$target" "$stage/old.app"
fi
if ! mv "$app" "$target"; then
    [[ ! -d "$stage/old.app" ]] || mv "$stage/old.app" "$target"
    exit 1
fi
echo "$target"
