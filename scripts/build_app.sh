#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/TagForge.app"

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>TagForge</string>
  <key>CFBundleDisplayName</key>
  <string>TagForge</string>
  <key>CFBundleIdentifier</key>
  <string>local.tagforge.app</string>
  <key>CFBundleVersion</key>
  <string>1.0.0</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleExecutable</key>
  <string>TagForge</string>
  <key>CFBundleIconFile</key>
  <string>TagForgeIcon</string>
  <key>CFBundleIconName</key>
  <string>TagForgeIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>10.15</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

cat > "$APP_DIR/Contents/PkgInfo" <<'PKG'
APPL????
PKG

SDK_PATH="/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk"
if [[ ! -d "$SDK_PATH" ]]; then
  SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
fi
mkdir -p "$ROOT_DIR/.build/module-cache"

xcrun swiftc "$ROOT_DIR/native/TagForgeNative.swift" \
  -parse-as-library \
  -sdk "$SDK_PATH" \
  -module-cache-path "$ROOT_DIR/.build/module-cache" \
  -o "$APP_DIR/Contents/MacOS/TagForge" \
  -framework SwiftUI \
  -framework AppKit

chmod +x "$APP_DIR/Contents/MacOS/TagForge"

if [[ -f "$ROOT_DIR/assets/TagForgeIcon.icns" ]]; then
  cp "$ROOT_DIR/assets/TagForgeIcon.icns" "$APP_DIR/Contents/Resources/TagForgeIcon.icns"
fi

echo "Built $APP_DIR"
