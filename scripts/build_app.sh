#!/bin/zsh
# Builds Tagwave.app next to this repository's root.
#   ./scripts/build_app.sh            optimized release build (default)
#   ./scripts/build_app.sh --debug    unoptimized build with debug info
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Tagwave"
APP_DIR="$ROOT_DIR/$APP_NAME.app"
MIN_MACOS="14.0"
ARCH="$(uname -m)"

CONFIG="release"
if [[ "${1:-}" == "--debug" ]]; then
  CONFIG="debug"
fi

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$ROOT_DIR/.build/module-cache"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundleDisplayName</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>io.github.omaaarkhan.Tagwave</string>
  <key>CFBundleVersion</key>
  <string>2.0.0</string>
  <key>CFBundleShortVersionString</key>
  <string>2.0.0</string>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIconFile</key>
  <string>TagwaveIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>$MIN_MACOS</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSHumanReadableCopyright</key>
  <string>Copyright © 2026 Omar Khan. MIT License.</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Folder</string>
      <key>CFBundleTypeRole</key>
      <string>Editor</string>
      <key>LSItemContentTypes</key>
      <array><string>public.folder</string></array>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
    </dict>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Audio</string>
      <key>CFBundleTypeRole</key>
      <string>Editor</string>
      <key>LSItemContentTypes</key>
      <array><string>public.audio</string><string>public.mpeg-4</string><string>public.m3u-playlist</string></array>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
    </dict>
  </array>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"

# Newer SDKs implement SwiftUI's @State as a macro whose plugin ships only with full Xcode.
# With the Command Line Tools alone, fall back to the newest installed SDK that doesn't need it.
PLUGIN_DIR="$(dirname "$(xcrun --find swiftc)")/../lib/swift/host/plugins"
needs_swiftui_macros() {
  grep -q 'type: "StateMacro"' "$1/System/Library/Frameworks/SwiftUICore.framework/Versions/A/Modules/SwiftUICore.swiftmodule/arm64e-apple-macos.swiftinterface" 2>/dev/null
}
if [[ ! -e "$PLUGIN_DIR/libSwiftUIMacros.dylib" ]] && needs_swiftui_macros "$SDK_PATH"; then
  for candidate in $(ls -d "$(dirname "$SDK_PATH")"/MacOSX[0-9]*.sdk 2>/dev/null | sort -V -r); do
    if ! needs_swiftui_macros "$candidate"; then
      echo "Note: using $(basename "$candidate") because $(basename "$SDK_PATH") needs SwiftUI macros from full Xcode."
      SDK_PATH="$candidate"
      break
    fi
  done
fi

SOURCES=("${(@f)$(find "$ROOT_DIR/native/Sources" -name '*.swift' | sort)}")

if [[ "$CONFIG" == "release" ]]; then
  OPT_FLAGS=(-O -whole-module-optimization)
else
  OPT_FLAGS=(-Onone -g)
fi

xcrun swiftc "${SOURCES[@]}" \
  -parse-as-library \
  -module-name Tagwave \
  -target "$ARCH-apple-macos$MIN_MACOS" \
  -sdk "$SDK_PATH" \
  "${OPT_FLAGS[@]}" \
  -module-cache-path "$ROOT_DIR/.build/module-cache" \
  -o "$APP_DIR/Contents/MacOS/$APP_NAME" \
  -framework SwiftUI \
  -framework AppKit

if [[ -f "$ROOT_DIR/assets/TagwaveIcon.icns" ]]; then
  cp "$ROOT_DIR/assets/TagwaveIcon.icns" "$APP_DIR/Contents/Resources/TagwaveIcon.icns"
fi

# Ad-hoc sign so macOS treats the bundle as one unit (Keychain access, Gatekeeper on this Mac).
codesign --force --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "Built $APP_DIR ($CONFIG, $ARCH, macOS $MIN_MACOS+)"
