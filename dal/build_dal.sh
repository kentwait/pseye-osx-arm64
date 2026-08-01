#!/bin/bash
# Build the PS3 Eye DAL plugin bundle.
# Usage: ./build_dal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DAL="$ROOT/dal"
BUILD="$ROOT/build/dal"
BUNDLE="$BUILD/PS3Eye.plugin"
CONTENTS="$BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

echo "==> Building PS3 Eye DAL plugin"
mkdir -p "$MACOS" "$RESOURCES"

LIBUSB_INC="$(brew --prefix libusb)/include"
LIBUSB_LIB="$(brew --prefix libusb)/lib"

# Compile the plugin (Objective-C++ sources + the ps3eye protocol library)
clang++ -std=c++11 -fobjc-arc -fmodules -O2 -mmacosx-version-min=12.0 \
    -I"$ROOT/src" -I"$LIBUSB_INC/libusb-1.0" \
    -dynamiclib \
    -o "$MACOS/PS3EyeDAL" \
    "$DAL/PS3EyeDALPlugInMain.mm" \
    "$DAL/PS3EyeDALPlugInInterface.mm" \
    "$DAL/PS3EyeDALObjectStore.mm" \
    "$DAL/PS3EyeDALDevice.mm" \
    "$DAL/PS3EyeDALStream.mm" \
    "$ROOT/src/ps3eye.cpp" \
    -framework CoreMediaIO -framework CoreMedia -framework CoreVideo \
    -framework Foundation -framework CoreFoundation -framework IOKit \
    -L"$LIBUSB_LIB" -lusb-1.0 \
    -Wl,-install_name,@rpath/PS3EyeDAL

# Copy the libusb dylib into the bundle so the plugin is self-contained
cp "$LIBUSB_LIB/libusb-1.0.dylib" "$MACOS/"
install_name_tool -change "$LIBUSB_LIB/libusb-1.0.dylib" @rpath/libusb-1.0.dylib "$MACOS/PS3EyeDAL" 2>/dev/null || true
install_name_tool -id @rpath/libusb-1.0.dylib "$MACOS/libusb-1.0.dylib" 2>/dev/null || true

cp "$DAL/Info.plist" "$CONTENTS/Info.plist"

# Ad-hoc code sign (required for DAL plugins to load)
codesign --force --sign - "$BUNDLE"

echo "==> Built $BUNDLE"
echo "    Install with:  ./install_dal.sh"
