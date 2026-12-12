#!/bin/bash
# Install just the user-facing app. No privileged actions or configuration changes.
set -euo pipefail
src="${1:?Expected application path}"
dest="${2:?Expected destination directory}"
mkdir -p "$dest"
app="$dest/AI安全启动器.app"
stage="$(mktemp -d "$dest/.launcher.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto "$src" "$stage/new.app"
codesign --verify --all-architectures --strict "$stage/new.app"
for item in "$stage/new.app" "$app"; do
    if [ -e "$item" ]; then
        [[ ! -L "$item" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$item/Contents/Info.plist")" == local.claude-switcher ]] || exit 1
    fi
done
if pgrep -x ClaudeSwitcher >/dev/null; then
    echo "请退出 AI 安全启动器后再更新。"; exit 1
fi
if [ -e "$app" ]; then mv "$app" "$stage/old.app"; fi
if ! mv "$stage/new.app" "$app"; then
    if [ -e "$stage/old.app" ]; then mv "$stage/old.app" "$app"; fi
    exit 1
fi
echo "✓ 已安装到 $app"
