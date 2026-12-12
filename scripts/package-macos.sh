#!/bin/bash
# Build only by default. --draft is an explicit, separate opt-in to a GitHub draft.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in ""|--draft) ;; *) echo "Usage: $0 [--draft]" >&2; exit 2 ;; esac
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' app/Info.plist)
tag="v$version"
name="AI-Launcher-$version-macOS-universal"
if [[ "${1:-}" == --draft ]]; then
    command -v gh >/dev/null
    [[ -z "$(git status --porcelain)" ]] || { echo "请先提交当前更改"; exit 1; }
    repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
    [[ "$(gh api "repos/$repo/commits/$tag" --jq .sha)" == "$(git rev-parse HEAD)" ]] || { echo "远程标签与本地提交不一致"; exit 1; }
fi
out="${DIST_DIR:-$PWD/dist}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
tmp="$(mktemp -d "$out/.release.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
export SWIFT_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-$tmp/cache}"
mkdir -p "$SWIFT_MODULE_CACHE_PATH"
shasum -a 256 -c SHA256SUMS
python3 -B -m unittest discover -s tests
bash scripts/test-ui.sh
pkg="$tmp/$name"
mkdir -p "$pkg"/{scripts,core,daemons,installer}
bash scripts/build-macos.sh "$pkg" universal
cp scripts/install-ui.sh "$pkg/scripts/"
cp core/{claude-switch.sh,stun-probe.py} "$pkg/core/"
cp daemons/{claude-bodyguard.sh,tz-watchdog.sh,local.claude-bodyguard.plist,local.tz-watchdog.plist,local.claude-update.plist} "$pkg/daemons/"
cp installer/{安装,卸载}.command "$pkg/installer/"
cp LICENSE SECURITY.md SHA256SUMS "$pkg/"
cp docs/macOS.md "$pkg/使用说明.md"
ditto -c -k --norsrc --keepParent "$pkg" "$tmp/$name.zip"
ditto -x -k "$tmp/$name.zip" "$tmp/verify"
(
    cd "$tmp/verify/$name"
    shasum -a 256 -c SHA256SUMS
    [[ -x installer/安装.command && -s core/stun-probe.py && -s scripts/install-ui.sh ]]
    app="AI安全启动器.app"
    codesign --verify --strict --all-architectures "$app"
    lipo "$app/Contents/MacOS/ClaudeSwitcher" -verify_arch arm64 x86_64
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" == "$version" ]]
)
(cd "$tmp" && shasum -a 256 "$name.zip" > "$name.zip.sha256")
mv "$tmp/$name.zip" "$tmp/$name.zip.sha256" "$out/"
echo "✓ $out/$name.zip"
if [[ "${1:-}" == --draft ]]; then
    gh release create "$tag" "$out/$name.zip" "$out/$name.zip.sha256" --repo "$repo" \
        --verify-tag --draft --prerelease --latest=false --title "AI 安全启动器 $version · macOS 测试版（未经 Apple 公证）" \
        --notes-file docs/macOS.md
fi
