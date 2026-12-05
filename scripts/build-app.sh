#!/usr/bin/env bash
# Build build/FileGuard.app: release binary + Info.plist, signed (ad-hoc by default) with the sandbox
# entitlements. Usage: scripts/build-app.sh [debug|release]   (CODESIGN_IDENTITY overrides "-")
source "$(dirname "$0")/_common.sh"
CONFIG="${1:-release}"
swift build -c "$CONFIG" --product FileGuard
BIN="$(swift build -c "$CONFIG" --show-bin-path)/FileGuard"
APP="$ROOT/build/FileGuard.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FileGuard"
cp FileGuard/Resources/Info.plist "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign "${CODESIGN_IDENTITY:--}" --options runtime \
  --entitlements FileGuard/Resources/FileGuard.entitlements "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
