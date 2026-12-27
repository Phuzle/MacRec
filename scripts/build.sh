#!/bin/bash
# Builds MacRec.app (sideload-ready). Usage: scripts/build.sh [--run]
#
# Signing, so macOS keeps Screen Recording, mic and camera grants across rebuilds
# (README "Signing" says how to make a certificate):
#   SIGN_ID="Some Identity"   sign with that identity; SIGN_ID=- forces an ad hoc signature
#   .signing-identity         otherwise, the identity named on its first line (gitignored, per Mac)
#   neither                   ad hoc, with a note
# VERSION=1.2.3 stamps CFBundleShortVersionString, UNIVERSAL=1 builds arm64 + x86_64
# (scripts/release.sh sets both).
set -euo pipefail
cd "$(dirname "$0")/.."

ID="${SIGN_ID:-}"
if [ -z "$ID" ] && [ -f .signing-identity ]; then
  ID="$(head -n 1 .signing-identity | tr -d '\r')"
fi
if [ -z "$ID" ]; then
  ID="-"
  echo "note: SIGN_ID isn't set and there's no .signing-identity file, so signing ad hoc." >&2
  echo "      macOS will ask again for Screen Recording, mic and camera access after each rebuild." >&2
elif [ "$ID" != "-" ] && ! security find-identity -p codesigning 2>/dev/null | grep -qF "\"$ID\""; then
  echo "error: no code-signing identity \"$ID\" in the keychain." >&2
  echo "       Create one (README, \"Signing\"), fix .signing-identity, or use SIGN_ID=- for ad hoc." >&2
  exit 1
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
cp Resources/rnnoise/*.rnnn "$APP/Contents/Resources/"   # default denoise model (README, "Credits")
codesign --force --deep --sign "$ID" --entitlements Resources/MacRec.entitlements "$APP"
if [ "$ID" = "-" ]; then echo "Built $APP (ad hoc signed)"; else echo "Built $APP (signed by \"$ID\")"; fi
[ "${1:-}" = "--run" ] && open "$APP"
exit 0
