#!/bin/bash
# Install the PS3 Eye driver app (which contains + activates the extension).
# Copies the app into /Applications and launches it; the app then submits the
# system extension activation request, and macOS asks for approval once.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build/driver/PS3EyeDriver.app"

if [ ! -d "$BUILD" ]; then
    echo "Driver not built yet. Run ./app/build.sh first." >&2
    exit 1
fi

echo "==> Installing to ~/Applications/PS3EyeDriver.app"
mkdir -p ~/Applications
rm -rf ~/Applications/PS3EyeDriver.app
cp -R "$BUILD" ~/Applications/
xattr -dr com.apple.quarantine ~/Applications/PS3EyeDriver.app 2>/dev/null || true

echo "==> Launching app to request extension activation"
open ~/Applications/PS3EyeDriver.app

echo ""
echo "Next: approve the PS3 Eye driver in System Settings → Privacy & Security."
echo "After approval, open QuickTime Player → File → New Movie Recording,"
echo "and select 'PS3 Eye' as the camera."
