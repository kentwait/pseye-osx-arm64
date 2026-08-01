#!/bin/bash
# Build the PS3 Eye CMIOExtension system extension + container app.
#
# Prerequisites:
#   - Xcode installed (xcode-select -p points to it)
#   - An Apple Development signing identity in the keychain. Create one in
#     Xcode: Settings > Accounts > your Apple ID > Manage Certificates > +
#     > "Apple Development". (A free personal team works.)
#
# Usage:
#   ./build.sh            # build with auto-detected signing identity
#   ./build.sh <identity> # build with a specific identity name/sha
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build/driver"
APP_BUNDLE="$BUILD/PS3EyeDriver.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/PSEyeApp"
EXT_DIR="$APP_BUNDLE/Contents/Library/SystemExtensions/io.github.kentwait.pseye.extension.systemextension"
EXT_BINARY="$EXT_DIR/Contents/MacOS/PSEyeExtension"

LIBUSB_INC="$(brew --prefix libusb)/include"
LIBUSB_LIB="$(brew --prefix libusb)/lib"

# --- signing identity ---
IDENTITY="${1:-}"
SIGN=1
if [ "$IDENTITY" = "--unsigned" ]; then
    SIGN=0
    IDENTITY=""
fi
if [ -z "$IDENTITY" ] && [ "$SIGN" = "1" ]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null |
               grep -E "Apple Development" | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
fi
if [ -z "$IDENTITY" ] && [ "$SIGN" = "1" ]; then
    echo "ERROR: No 'Apple Development' signing identity found." >&2
    echo "Create one in Xcode: Settings > Accounts > Manage Certificates > + > Apple Development" >&2
    echo "(or build unsigned for testing: ./build.sh --unsigned)" >&2
    exit 1
fi
if [ "$SIGN" = "1" ]; then
    echo "==> Signing identity: $IDENTITY"
else
    echo "==> Building unsigned (testing only)"
fi

# --- team ID (from the certificate) ---
TEAM_ID=""
if [ "$SIGN" = "1" ]; then
    TEAM_ID=$(security find-certificate -c "$IDENTITY" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -E 's/.*OU=([A-Z0-9]{10}).*/\1/' | head -1)
    if [ -z "$TEAM_ID" ] || ! echo "$TEAM_ID" | grep -qE '^[A-Z0-9]{10}$'; then
        TEAM_ID=$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -E 's/.*OU=([A-Z0-9]{10}).*/\1/' | head -1)
    fi
    if [ -z "$TEAM_ID" ]; then
        echo "ERROR: could not determine Team ID from identity." >&2
        exit 1
    fi
    echo "==> Team ID: $TEAM_ID"
fi

rm -rf "$BUILD"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Library/SystemExtensions"
mkdir -p "$EXT_DIR/Contents/MacOS"

# --- 1. C shim + ps3eye library objects ---
echo "==> Compiling ps3eye library + C shim"
clang++ -std=c++11 -O2 -I"$ROOT/src" -I"$LIBUSB_INC/libusb-1.0" \
    -c "$ROOT/src/ps3eye.cpp" -o "$BUILD/ps3eye.o"
clang++ -std=c++11 -O2 -I"$ROOT/src" -I"$LIBUSB_INC/libusb-1.0" -I"$ROOT/extension" \
    -c "$ROOT/extension/pseye_capi.cpp" -o "$BUILD/pseye_capi.o"

# --- 2. Extension binary (Swift + C objects) ---
echo "==> Building extension binary"
swiftc -O \
    -Xcc -I"$ROOT/src" -Xcc -I"$LIBUSB_INC/libusb-1.0" \
    "$ROOT/extension/Sources/main.swift" \
    "$ROOT/extension/Sources/pseye_bridge.swift" \
    "$ROOT/extension/Sources/PSEyeProviderSource.swift" \
    "$ROOT/extension/Sources/PSEyeDeviceSource.swift" \
    "$ROOT/extension/Sources/PSEyeStreamSource.swift" \
    "$BUILD/ps3eye.o" "$BUILD/pseye_capi.o" \
    -lc++ -L"$LIBUSB_LIB" -lusb-1.0 \
    -framework CoreMediaIO -framework CoreVideo -framework CoreMedia \
    -framework Foundation -framework IOKit \
    -o "$EXT_BINARY"

# --- 3. Extension Info.plist + entitlements (substitute Team ID) ---
echo "==> Assembling extension bundle"
if [ "$SIGN" = "1" ]; then
    sed -e "s/\$(TeamIdentifierPrefix)/$TEAM_ID./" "$ROOT/extension/Info.plist" \
        > "$EXT_DIR/Contents/Info.plist"
    sed -e "s/\$(TeamIdentifierPrefix)/$TEAM_ID./" "$ROOT/extension/entitlements.plist" \
        > "$BUILD/extension-entitlements.plist"
else
    sed -e "s/\$(TeamIdentifierPrefix)//" "$ROOT/extension/Info.plist" \
        > "$EXT_DIR/Contents/Info.plist"
    cp "$ROOT/extension/entitlements.plist" "$BUILD/extension-entitlements.plist"
fi

# Copy libusb into the extension (sandboxed processes need it locally)
cp "$LIBUSB_LIB/libusb-1.0.dylib" "$EXT_DIR/Contents/MacOS/"
install_name_tool -change "$LIBUSB_LIB/libusb-1.0.dylib" @rpath/libusb-1.0.dylib "$EXT_BINARY" 2>/dev/null || true
install_name_tool -id @rpath/libusb-1.0.dylib "$EXT_DIR/Contents/MacOS/libusb-1.0.dylib" 2>/dev/null || true

echo "==> Signing extension"
if [ "$SIGN" = "1" ]; then
    codesign --force --sign "$IDENTITY" \
        --entitlements "$BUILD/extension-entitlements.plist" \
        --options runtime \
        "$EXT_DIR"
else
    codesign --force --sign - "$EXT_DIR"
fi

# --- 4. Container app ---
echo "==> Building container app"
swiftc -O -parse-as-library \
    -framework SwiftUI -framework AppKit -framework SystemExtensions \
    "$ROOT/app/PSEyeApp.swift" \
    -o "$APP_BINARY"

if [ "$SIGN" = "1" ]; then
    sed -e "s/\$(TeamIdentifierPrefix)/$TEAM_ID./" "$ROOT/app/Info.plist" > "$APP_BUNDLE/Contents/Info.plist"
    sed -e "s/\$(TeamIdentifierPrefix)/$TEAM_ID./" "$ROOT/app/entitlements.plist" > "$BUILD/app-entitlements.plist"
else
    sed -e "s/\$(TeamIdentifierPrefix)//" "$ROOT/app/Info.plist" > "$APP_BUNDLE/Contents/Info.plist"
    cp "$ROOT/app/entitlements.plist" "$BUILD/app-entitlements.plist"
fi

echo "==> Signing app"
if [ "$SIGN" = "1" ]; then
    codesign --force --sign "$IDENTITY" \
        --entitlements "$BUILD/app-entitlements.plist" \
        --options runtime \
        "$APP_BUNDLE"
else
    codesign --force --sign - \
        --entitlements "$BUILD/app-entitlements.plist" \
        "$APP_BUNDLE"
fi

echo ""
echo "==> Built $APP_BUNDLE"
echo "    Extension: $EXT_DIR"
echo "    Install with:  ./install.sh"
