#!/usr/bin/env bash
# Build build/FileGuard.app: release binary + Info.plist, signed (ad-hoc by default) with the sandbox
# entitlements. Usage: scripts/build-app.sh [debug|release]   (CODESIGN_IDENTITY overrides "-")
source "$(dirname "$0")/_common.sh"
CONFIG="${1:-release}"
# Reproducible builds: zero object-file timestamps in the debug map, so the same source and toolchain give a
# byte-identical binary (verified in Phase 10: two clean builds → same SHA-256 and LC_UUID).
export ZERO_AR_DATE=1
# -oso_prefix: debug-map paths relative to the checkout, so the link (and its LC_UUID) doesn't depend on where the
# source lives; the release binary is then stripped of the debug map entirely (below).
LINK_FLAGS=(-Xlinker -oso_prefix -Xlinker "$ROOT/")
# Release: no debug info at all (it would only be stripped below, but it already shaped the link's LC_UUID with
# absolute source paths). Result: the same source + toolchain give the same binary in any checkout folder.
[[ "$CONFIG" == "release" ]] && LINK_FLAGS+=(-Xswiftc -gnone)
swift build -c "$CONFIG" --product FileGuard "${LINK_FLAGS[@]}"
BIN="$(swift build -c "$CONFIG" "${LINK_FLAGS[@]}" --show-bin-path)/FileGuard"
APP="$ROOT/build/FileGuard.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FileGuard"
if [[ "$CONFIG" == "release" ]]; then
  # Remove the debug map (N_OSO/N_SO stabs): it holds absolute build paths, i.e. the builder's user name and folder
  # layout (found in Phase 10). Distributed binaries must not contain them. Also makes builds path-independent.
  strip -S "$APP/Contents/MacOS/FileGuard"
fi
cp FileGuard/Resources/Info.plist "$APP/Contents/Info.plist"
cp FileGuard/Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign "${CODESIGN_IDENTITY:--}" --options runtime \
  --entitlements FileGuard/Resources/FileGuard.entitlements "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
