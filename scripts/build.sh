#!/bin/bash
# Builds MacRec.app (sideload-ready). Usage: scripts/build.sh [--run]
#
# Signing, so macOS keeps Screen Recording, mic and camera grants across rebuilds:
#   SIGN_ID="Some Identity"  sign with that identity (SIGN_ID=- forces an ad hoc signature)
#   otherwise                "Paired Local Signing" if it is in the keychain, else ad hoc
# VERSION=1.2.3 stamps CFBundleShortVersionString, UNIVERSAL=1 builds arm64 + x86_64
# (scripts/release.sh sets both).
set -euo pipefail
cd "$(dirname "$0")/.."

DEFAULT_SIGN_ID="Paired Local Signing"
if [ -n "${SIGN_ID:-}" ]; then
  ID="$SIGN_ID"
elif security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$DEFAULT_SIGN_ID\""; then
  ID="$DEFAULT_SIGN_ID"
else
  ID="-"
  echo "note: no \"$DEFAULT_SIGN_ID\" certificate in the keychain and SIGN_ID isn't set, so signing ad hoc." >&2
  echo "      macOS will ask again for Screen Recording, mic and camera access after each rebuild." >&2
fi

ARCH_FLAGS=()
[ -n "${UNIVERSAL:-}" ] && ARCH_FLAGS=(--arch arm64 --arch x86_64)
swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)/MacRec"
APP="build/MacRec.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacRec"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -n "${VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "$APP/Contents/Info.plist"
fi
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --deep --sign "$ID" --entitlements Resources/MacRec.entitlements "$APP"
if [ "$ID" = "-" ]; then echo "Built $APP (ad hoc signed)"; else echo "Built $APP (signed by \"$ID\")"; fi
[ "${1:-}" = "--run" ] && open "$APP"
exit 0
