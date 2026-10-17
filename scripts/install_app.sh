#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="TagForge.app"
SOURCE_APP="$ROOT_DIR/$APP_NAME"
DEST_APP="/Applications/$APP_NAME"

"$ROOT_DIR/scripts/build_app.sh"

if [[ ! -d "$SOURCE_APP" ]]; then
  echo "Missing built app at $SOURCE_APP" >&2
  exit 1
fi

ditto "$SOURCE_APP" "$DEST_APP"
codesign --force --deep --sign - "$DEST_APP" >/dev/null
touch "$DEST_APP"

echo "Installed $DEST_APP"
