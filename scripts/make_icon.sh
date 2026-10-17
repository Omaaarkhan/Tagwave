#!/bin/zsh
# Builds assets/TagForgeIcon.icns and assets/TagForgeIcon.png from the SVG sources in assets/icon/.
# Renderer order: rsvg-convert (if installed), then a WebKit snapshot (scripts/render_svg.swift).
# qlmanage is not used because its thumbnails have an opaque background.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MAIN_SVG="$ROOT_DIR/assets/icon/tagforge-icon.svg"
SMALL_SVG="$ROOT_DIR/assets/icon/tagforge-icon-small.svg"
WORK="$(mktemp -d -t tagforge-icon)"
trap 'rm -rf "$WORK"' EXIT
ICONSET="$WORK/TagForgeIcon.iconset"
mkdir -p "$ICONSET" "$WORK/module-cache"

render() {
  local svg="$1" out="$2"
  if command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w 1024 -h 1024 -b none "$svg" -o "$out"
  else
    xcrun swift -module-cache-path "$WORK/module-cache" "$ROOT_DIR/scripts/render_svg.swift" "$svg" "$out" 1024
  fi
}

render "$MAIN_SVG" "$WORK/main.png"
render "$SMALL_SVG" "$WORK/small.png"

resize() {
  local src="$1" px="$2" name="$3"
  sips -z "$px" "$px" "$src" --out "$ICONSET/$name" >/dev/null
}

# Simplified art for the smallest sizes, full art from 32@2x up.
resize "$WORK/small.png" 16 icon_16x16.png
resize "$WORK/small.png" 32 icon_16x16@2x.png
resize "$WORK/small.png" 32 icon_32x32.png
resize "$WORK/main.png" 64 icon_32x32@2x.png
resize "$WORK/main.png" 128 icon_128x128.png
resize "$WORK/main.png" 256 icon_128x128@2x.png
resize "$WORK/main.png" 256 icon_256x256.png
resize "$WORK/main.png" 512 icon_256x256@2x.png
resize "$WORK/main.png" 512 icon_512x512.png
cp "$WORK/main.png" "$ICONSET/icon_512x512@2x.png"

iconutil -c icns "$ICONSET" -o "$ROOT_DIR/assets/TagForgeIcon.icns"
cp "$WORK/main.png" "$ROOT_DIR/assets/TagForgeIcon.png"
echo "Wrote assets/TagForgeIcon.icns and assets/TagForgeIcon.png"
