#!/bin/bash
# Builds MacRec.app (sideload-ready). Usage: scripts/build.sh [--run]
# Set SIGN_ID to a stable code-signing identity so macOS keeps your permission grants across rebuilds.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/MacRec"
APP="build/MacRec.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacRec"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --deep --sign "${SIGN_ID:--}" --entitlements Resources/MacRec.entitlements "$APP"
echo "Built $APP"
[ "${1:-}" = "--run" ] && open "$APP"
exit 0
