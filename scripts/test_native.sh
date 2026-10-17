#!/bin/zsh
# Compiles the Core sources with a small test runner and runs it.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT_DIR/.build/module-cache"
xcrun swiftc -parse-as-library -O \
  -module-cache-path "$ROOT_DIR/.build/module-cache" \
  "$ROOT_DIR"/native/Sources/Core/*.swift "$ROOT_DIR/native/Tests/CoreTests.swift" \
  -o "$ROOT_DIR/.build/core-tests"
"$ROOT_DIR/.build/core-tests"
