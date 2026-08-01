#!/bin/bash
# Install the PS3 Eye DAL plugin so macOS apps can see the camera.
#
# User-level install (no sudo): works for most apps run by this user.
#   ./install_dal.sh
#
# System-wide install (all users, needs admin password): required for
# sandboxed apps like FaceTime.
#   sudo ./install_dal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE="$ROOT/build/dal/PS3Eye.plugin"

if [ ! -d "$BUNDLE" ]; then
    echo "Plugin not built yet. Run ./dal/build_dal.sh first." >&2
    exit 1
fi

if [ "$(id -u)" = "0" ]; then
    DEST="/Library/CoreMediaIO/Plug-Ins/DAL"
else
    DEST="$HOME/Library/CoreMediaIO/Plug-Ins/DAL"
fi

mkdir -p "$DEST"
rm -rf "$DEST/PS3Eye.plugin"
cp -R "$BUNDLE" "$DEST/"
codesign --force --sign - "$DEST/PS3Eye.plugin"

echo "Installed to $DEST/PS3Eye.plugin"
echo ""
echo "To use the camera:"
echo "  1. Make sure the PS3 Eye is plugged in"
echo "  2. Quit and reopen the app you want to use (QuickTime Player, OBS, ...)"
echo "  3. Select 'PS3 Eye' as the camera"
echo ""
echo "Tip: default mode is 640x480 @ 60fps. For 320x240 @ 125fps:"
echo "  defaults write io.github.kentwait.pseye.dal-plugin Width 320"
echo "  defaults write io.github.kentwait.pseye.dal-plugin Height 240"
echo "  defaults write io.github.kentwait.pseye.dal-plugin FPS 125"
echo "  (restart the app afterwards)"
