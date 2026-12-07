#!/usr/bin/env bash
# Verifies release artifacts in a dist folder (default build/dist). Read-only except for temporary copies.
# Checks: checksums; ZIP and DMG contain the same signed app; strict signature; exact entitlements; Info.plist;
# icon; architecture; no local paths in the binary; in-sandbox self-test of the packaged copy; Gatekeeper's verdict.
# Exit status 0 = every check that CAN pass passed (Gatekeeper rejection of an un-notarized build is reported, not
# counted as a failure, because it is expected until the app is notarized).
source "$(dirname "$0")/_common.sh"
DIST="${1:-$ROOT/build/dist}"
fail=0
ok()   { echo "  ✔ $1"; }
bad()  { echo "  ✘ $1"; fail=1; }
note() { echo "  • $1"; }

echo "Verifying $DIST"
ZIP=$(ls "$DIST"/*.zip | head -1); DMG=$(ls "$DIST"/*.dmg | head -1)
(cd "$DIST" && shasum -a 256 -c SHA256SUMS >/dev/null 2>&1) && ok "SHA256SUMS match" || bad "checksum mismatch"

WORK=$(mktemp -d)
trap 'hdiutil detach -quiet "$WORK/mnt" 2>/dev/null || true; rm -rf "$WORK"' EXIT
ditto -x -k "$ZIP" "$WORK/zip" && ok "ZIP extracts" || bad "ZIP does not extract"
APP="$WORK/zip/FileGuard.app"
mkdir -p "$WORK/mnt"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$WORK/mnt" "$DMG" && ok "DMG mounts read-only" || bad "DMG does not mount"
[[ -L "$WORK/mnt/Applications" ]] && ok "DMG has an Applications link" || bad "DMG lacks the Applications link"
if cmp -s "$APP/Contents/MacOS/FileGuard" "$WORK/mnt/FileGuard.app/Contents/MacOS/FileGuard"; then ok "ZIP and DMG contain the identical binary"; else bad "ZIP and DMG binaries differ"; fi

codesign --verify --deep --strict "$APP" 2>/dev/null && ok "signature valid (codesign --verify --deep --strict)" || bad "signature invalid"
SIG=$(codesign -dvv "$APP" 2>&1)
if grep -q "Signature=adhoc" <<<"$SIG"; then note "signed ad-hoc (no Developer ID)"; else note "$(grep -m1 Authority <<<"$SIG")"; fi
grep -qE "flags=0x[0-9a-f]+\([^)]*runtime[^)]*\)" <<<"$SIG" && ok "hardened runtime enabled" || bad "hardened runtime missing"
ENT=$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert json -o - - 2>/dev/null)
EXPECTED='{"com.apple.security.app-sandbox":true,"com.apple.security.files.bookmarks.app-scope":true,"com.apple.security.files.user-selected.read-write":true}'
[[ "$(python3 -c "import json,sys;print(json.dumps(json.loads(sys.argv[1]),sort_keys=True,separators=(',',':')))" "$ENT")" == "$EXPECTED" ]] \
  && ok "entitlements are exactly: sandbox, user-selected read-write, app-scope bookmarks" || bad "unexpected entitlements: $ENT"

PL="$APP/Contents/Info.plist"
note "version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PL") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PL")), minimum macOS $(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PL")"
[[ -f "$APP/Contents/Resources/AppIcon.icns" ]] && ok "app icon present" || bad "app icon missing"
note "architectures: $(lipo -archs "$APP/Contents/MacOS/FileGuard")"
BINARY="$APP/Contents/MacOS/FileGuard"
# Raw bytes AND the symbol table (debug-map paths are invisible to a plain `strings` scan).
if LC_ALL=C grep -aqE "/Users/[^/]+/|/private/var/folders/" "$BINARY" || nm -a "$BINARY" 2>/dev/null | grep -qE " (OSO|SO) /"; then
  bad "binary contains local build paths"
else
  ok "no local build paths in the binary (raw bytes + symbol table)"
fi
if strings "$APP/Contents/MacOS/FileGuard" | grep -qiE "URLSession|NWConnection"; then bad "networking symbols found"; else ok "no networking APIs referenced"; fi

if "$APP/Contents/MacOS/FileGuard" --self-test 2>/dev/null | grep -q '"result" : "pass"'; then ok "packaged app passes its in-sandbox self-test"; else bad "packaged app self-test failed"; fi

# Gatekeeper, as a downloaded copy would be judged (quarantine attribute added to a temporary copy).
ditto "$APP" "$WORK/q/FileGuard.app"
xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");Safari;" "$WORK/q/FileGuard.app"
GK=$(spctl --assess --type execute -vv "$WORK/q/FileGuard.app" 2>&1 || true)
if grep -q "accepted" <<<"$GK"; then ok "Gatekeeper accepts the downloaded app"; else note "Gatekeeper: $(head -1 <<<"$GK" | sed "s|$WORK/q/||") — expected for an un-notarized build; see docs/INSTALL.md"; fi

[[ $fail -eq 0 ]] && echo "All verifiable checks passed." || echo "Verification FAILED."
exit $fail
