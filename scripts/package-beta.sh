#!/usr/bin/env bash
# Package a beta build: build/FileGuard-<version>.zip + .sha256 (local only; nothing is uploaded).
# Usage: scripts/package-beta.sh [label]   e.g. scripts/package-beta.sh beta.1
source "$(dirname "$0")/_common.sh"
LABEL="${1:-beta}"
"$ROOT/scripts/test.sh" >/dev/null || { echo "Tests failed — not packaging."; exit 1; }
"$ROOT/scripts/build-app.sh" release
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/build/FileGuard.app/Contents/Info.plist")
NAME="FileGuard-$VERSION-$LABEL"
cd "$ROOT/build"
rm -f "$NAME.zip" "$NAME.zip.sha256"
ditto -c -k --sequesterRsrc --keepParent FileGuard.app "$NAME.zip"
shasum -a 256 "$NAME.zip" > "$NAME.zip.sha256"
echo "Packaged build/$NAME.zip"
cat "$NAME.zip.sha256"
echo "Note: ad-hoc signed and not notarized — testers must Control-click › Open (see docs/BETA_TESTING.md)."
