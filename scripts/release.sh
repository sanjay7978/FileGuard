#!/usr/bin/env bash
# Builds release artifacts LOCALLY (nothing is uploaded or published):
#   build/dist/FileGuard-<version>-<label>.zip, .dmg, SHA256SUMS, BUILD_INFO.txt
# Steps: clean reproducible release build → full test suite → signed bundle → in-sandbox self-test → package →
# scripts/verify-release.sh. Usage: scripts/release.sh [label]   (default label: beta.1)
# Signing: ad-hoc unless CODESIGN_IDENTITY names a "Developer ID Application" identity (see docs/RELEASE.md).
source "$(dirname "$0")/_common.sh"
LABEL="${1:-beta.1}"
DIST="$ROOT/build/dist"

if [[ -n "$(git status --porcelain 2>/dev/null)" ]]; then
  echo "warning: the working tree has uncommitted changes; BUILD_INFO will say so."
fi
rm -rf "$ROOT/.build/arm64-apple-macosx/release"
"$ROOT/scripts/test.sh" >/dev/null || { echo "Tests failed — no release built."; exit 1; }
"$ROOT/scripts/build-app.sh" release
APP="$ROOT/build/FileGuard.app"
"$APP/Contents/MacOS/FileGuard" --self-test >/dev/null || { echo "In-sandbox self-test failed."; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
NAME="FileGuard-$VERSION-$LABEL"
rm -rf "$DIST"; mkdir -p "$DIST"

# ZIP (ditto keeps the bundle's attributes and signature intact).
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/$NAME.zip"

# DMG: the app, a link to /Applications and a short read-me.
STAGE="$(mktemp -d)/FileGuard"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/FileGuard.app"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT/docs/INSTALL.md" "$STAGE/Read Me First.md"
cp "$ROOT/LICENSE" "$STAGE/LICENSE.txt"
hdiutil create -quiet -volname "FileGuard $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DIST/$NAME.dmg"
rm -rf "$(dirname "$STAGE")"

SIGNATURE=$(codesign -dvv "$APP" 2>&1 | grep -E "^Signature|^Authority|^TeamIdentifier" | tr '\n' ' ')
{
  echo "FileGuard $VERSION ($BUILD) — $LABEL"
  echo "Built: $(date -u +%Y-%m-%dT%H:%M:%SZ) on $(sw_vers -productName) $(sw_vers -productVersion) ($(uname -m))"
  echo "Source: $(git rev-parse HEAD 2>/dev/null || echo unknown)$( [[ -n "$(git status --porcelain 2>/dev/null)" ]] && echo ' (uncommitted changes)')"
  echo "Toolchain: $(swift --version 2>&1 | head -1)"
  echo "SDK: $(xcrun --show-sdk-version 2>/dev/null || echo unknown)"
  echo "Architectures: $(lipo -archs "$APP/Contents/MacOS/FileGuard")"
  echo "Signing: $SIGNATURE"
  echo "Notarized: no"
  echo "Binary SHA-256: $(shasum -a 256 "$APP/Contents/MacOS/FileGuard" | cut -d' ' -f1)"
} > "$DIST/BUILD_INFO.txt"
(cd "$DIST" && shasum -a 256 "$NAME.zip" "$NAME.dmg" > SHA256SUMS)

"$ROOT/scripts/verify-release.sh" "$DIST"
echo "Release artifacts (local only): $DIST"
