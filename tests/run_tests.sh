#!/bin/bash
# run_tests.sh — build + run the PSEyeServer test suite.
#
# Compiles the REAL server code (server/PSEyeServer.swift) against the stub
# camera (tests/stub_camera.c) — no hardware, no libusb required. Exits
# nonzero if any test fails.
#
# Usage: ./tests/run_tests.sh

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="${TMPDIR:-/tmp}/pseye-tests-build"
mkdir -p "$BUILD"

echo "==> Compiling test binary (real server + stub camera)"
swiftc -O \
    "$ROOT/server/PSEyeServer.swift" \
    "$ROOT/server/PageHTML.swift" \
    "$ROOT/tests/server_tests.swift" \
    "$ROOT/extension/Sources/pseye_bridge.swift" \
    "$ROOT/tests/stub_camera.c" \
    -framework Foundation -framework ImageIO -framework Network \
    -framework CoreGraphics -framework UniformTypeIdentifiers \
    -o "$BUILD/pseye_server_tests" 2>&1 | grep -E "error:" | head -20

if [ ! -x "$BUILD/pseye_server_tests" ]; then
    echo "BUILD FAILED"
    exit 2
fi

echo ""
"$BUILD/pseye_server_tests"
RC=$?
echo ""
if [ $RC -eq 0 ]; then
    echo "SUITE PASSED"
else
    echo "SUITE FAILED (exit $RC)"
fi
exit $RC
