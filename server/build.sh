#!/bin/bash
# Build the PS3 Eye menu-bar app (MJPEG server).
# No signing identity or entitlements required — ad-hoc signing only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build/cam"
APP="$BUILD/PSEyeCam.app"
BIN="$APP/Contents/MacOS/PSEyeCam"

LIBUSB_INC="$(brew --prefix libusb)/include"
LIBUSB_LIB="$(brew --prefix libusb)/lib"

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS"

echo "==> Compiling ps3eye library + C shim"
clang++ -std=c++11 -O2 -I"$ROOT/src" -I"$LIBUSB_INC/libusb-1.0" \
    -c "$ROOT/src/ps3eye.cpp" -o "$BUILD/ps3eye.o"
clang++ -std=c++11 -O2 -I"$ROOT/src" -I"$LIBUSB_INC/libusb-1.0" -I"$ROOT/extension" \
    -c "$ROOT/extension/pseye_capi.cpp" -o "$BUILD/pseye_capi.o"

echo "==> Building app binary"
swiftc -O \
    "$ROOT/server/PSEyeServer.swift" \
    "$ROOT/server/PageHTML.swift" \
    "$ROOT/server/main.swift" \
    "$ROOT/extension/Sources/pseye_bridge.swift" \
    "$BUILD/ps3eye.o" "$BUILD/pseye_capi.o" \
    -lc++ -L"$LIBUSB_LIB" -lusb-1.0 \
    -framework AppKit -framework Foundation -framework Network \
    -framework ImageIO -framework UniformTypeIdentifiers \
    -o "$BIN"

# Bundle libusb alongside (avoid linking to /opt/homebrew at runtime)
cp "$LIBUSB_LIB/libusb-1.0.dylib" "$APP/Contents/MacOS/"
install_name_tool -change "$LIBUSB_LIB/libusb-1.0.dylib" @rpath/libusb-1.0.dylib "$BIN" 2>/dev/null || true
install_name_tool -id @rpath/libusb-1.0.dylib "$APP/Contents/MacOS/libusb-1.0.dylib" 2>/dev/null || true

# Re-sign the bundled dylib: install_name_tool invalidated its original
# (Homebrew) signature, so codesign --verify --deep would report the bundle
# as "code or signature have been modified" on this subcomponent.
codesign --force --sign - "$APP/Contents/MacOS/libusb-1.0.dylib"

cp "$ROOT/server/Info.plist" "$APP/Contents/Info.plist"

echo "==> Ad-hoc signing"
codesign --force --sign - "$APP"

echo ""
echo "==> Built $APP"
echo "    Install: cp -R \"$APP\" ~/Applications/"
echo "    Run:     open ~/Applications/PSEyeCam.app"
