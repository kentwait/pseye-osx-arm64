#!/bin/bash
# smoke_app.sh — build PSEyeCam and verify the app bundle is intact.
#
# Hardware-free: no camera is needed to build, sign (ad-hoc), or inspect
# the bundle. Catches broken builds, missing binaries, missing bundled
# libusb, an invalid dylib signature (install_name_tool invalidates it —
# see server/build.sh), and wrong Info.plist keys.
#
# Usage: ./tests/smoke_app.sh

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/cam/PSEyeCam.app"
BIN="$APP/Contents/MacOS/PSEyeCam"
PLIST="$APP/Contents/Info.plist"
fails=0

say_ok()   { echo "  ok $1"; }
say_fail() { echo "  FAIL $1"; fails=$((fails + 1)); }

echo "==> Building PSEyeCam (server/build.sh)"
if ! "$ROOT/server/build.sh" >/dev/null; then
    echo "BUILD FAILED"
    exit 2
fi

echo "==> Verifying bundle"
if [ -x "$BIN" ]; then
    say_ok "binary exists and is executable"
else
    say_fail "binary missing: $BIN"
fi

if file "$BIN" | grep -c "arm64" > /dev/null; then
    say_ok "binary is arm64"
else
    say_fail "binary is not arm64 ($(file "$BIN"))"
fi

if [ -f "$APP/Contents/MacOS/libusb-1.0.dylib" ]; then
    say_ok "libusb bundled"
else
    say_fail "libusb-1.0.dylib not bundled"
fi

# Strict deep verify: every nested component (incl. the re-signed libusb
# dylib) must carry a valid signature.
if codesign --verify --deep --strict "$APP" 2>/dev/null; then
    say_ok "codesign --verify --deep --strict passes"
else
    say_fail "codesign deep verification failed (dylib not re-signed?)"
fi

check_plist() {
    local key="$1" expected="$2" got
    got="$(/usr/libexec/PlistBuddy -c "Print :$key" "$PLIST" 2>/dev/null)"
    if [ "$got" = "$expected" ]; then
        say_ok "Info.plist $key = $expected"
    else
        say_fail "Info.plist $key expected '$expected', got '$got'"
    fi
}

check_plist CFBundleIdentifier io.github.kentwait.pseye.cam
check_plist LSUIElement true
check_plist NSDisableAutomaticTermination true

echo ""
if [ "$fails" -eq 0 ]; then
    echo "SMOKE PASSED"
    exit 0
fi
echo "SMOKE FAILED ($fails check(s))"
exit 1
