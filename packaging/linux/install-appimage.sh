#!/usr/bin/env bash
# Install a built Forge AppImage for the current user and register forge://.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
APPIMAGE="${1:-$REPO_ROOT/Forge-x86_64.AppImage}"
APP_ID="app.forge.forge"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
DESKTOP_DIR="$DATA_HOME/applications"
ICON_DIR="$DATA_HOME/icons/hicolor/256x256/apps"
DESKTOP_FILE="$DESKTOP_DIR/$APP_ID.desktop"

if [ ! -x "$APPIMAGE" ]; then
  echo "ERROR: executable AppImage not found: $APPIMAGE" >&2
  echo "Build it first with: bash packaging/linux/build-appimage.sh" >&2
  exit 1
fi
if ! command -v xdg-mime >/dev/null 2>&1; then
  echo "ERROR: xdg-mime is required (package: xdg-utils)." >&2
  exit 1
fi
APPIMAGE="$(readlink -f "$APPIMAGE")"
case "$APPIMAGE" in
  *'"'*|*$'\n'*) echo "ERROR: unsupported AppImage path." >&2; exit 1 ;;
esac

mkdir -p "$DESKTOP_DIR" "$ICON_DIR"
install -m 0644 "$REPO_ROOT/assets/packaging/forge.png" "$ICON_DIR/forge.png"
cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Type=Application
Name=Forge
Comment=Forge — Build Better Every Day.
Exec="$APPIMAGE" %u
Icon=forge
Categories=Utility;Office;
MimeType=x-scheme-handler/forge;
Terminal=false
StartupNotify=true
EOF

command -v update-desktop-database >/dev/null 2>&1 && \
  update-desktop-database "$DESKTOP_DIR"
xdg-mime default "$APP_ID.desktop" x-scheme-handler/forge
HANDLER="$(xdg-mime query default x-scheme-handler/forge)"
if [ "$HANDLER" != "$APP_ID.desktop" ]; then
  echo "ERROR: forge:// handler registration failed (got: $HANDLER)." >&2
  exit 1
fi
echo "Installed Forge OAuth handler: forge:// -> $APPIMAGE"
