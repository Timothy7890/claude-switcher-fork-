#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -DLAUNCHER_TEST -parse-as-library -target "$(uname -m)-apple-macos13.0" \
  -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-$tmp/cache}" app/main.swift tests/LauncherTests.swift -o "$tmp/test-ui"
"$tmp/test-ui" "$@"
