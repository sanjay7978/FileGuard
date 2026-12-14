# Release process

How FileGuard releases are versioned, built, verified and (only with the owner's explicit approval) published.

## Versioning

- **Version.** `CFBundleShortVersionString` follows [SemVer](https://semver.org): `MAJOR.MINOR.PATCH`. It stays below 1.0 until the first stable release.
- **Build number.** `CFBundleVersion` is an integer that increases with every distributed build.
- **Release labels.** Pre-releases carry a label in the artifact name and the git tag: `0.1.0-beta.1`, `0.1.0-beta.2`, `0.1.0-rc.1`. The app version stays `0.1.0`, and `FGReleaseChannel` in Info.plist says `beta`.
- **Changelog.** Every release has a dated section in [CHANGELOG.md](../CHANGELOG.md) (Keep a Changelog format). The `[Unreleased]` section becomes the release's section.
- **Tags.** `v0.1.0-beta.1` is an annotated tag on the commit the artifacts were built from (BUILD_INFO records the commit).

## Building release artifacts (local, nothing is uploaded)

```bash
scripts/release.sh beta.1
```

It runs these steps in order:
1. Clean the release build products.
2. Run the full test suite. The script stops if any test fails.
3. Build the bundle with `scripts/build-app.sh release`.
4. Run the in-sandbox self-test.
5. Create `build/dist/FileGuard-<version>-<label>.zip` and `.dmg` (the app, an Applications link and *Read Me First*), plus `SHA256SUMS` and `BUILD_INFO.txt`.
6. Run `scripts/verify-release.sh`.

### Reproducibility

For release builds, `scripts/build-app.sh` does three things:
- builds without debug information (`-Xswiftc -gnone`), with debug-map paths made relative (`-oso_prefix`);
- strips any remaining debug map (`strip -S`) before signing;
- sets `ZERO_AR_DATE=1`, so the linker writes no object-file timestamps.

With the same source commit and the same toolchain (recorded in BUILD_INFO), clean builds produce a **byte-identical binary and signature in any checkout folder**: same SHA-256, same `LC_UUID`.
- Verified on 2026-12-08 with Swift 6.3.3 and the Command Line Tools: two clean builds in the project folder, and a build from a fresh copy in a different folder.
- The release binary contains **no local build paths**. An earlier candidate leaked `/Users/<name>/…` through the debug map; that was found and fixed in Phase 10, and `verify-release.sh` now checks the raw bytes and the symbol table.
- Crash reports still show function names (the symbol table is kept), but without line numbers.

The ZIP and DMG containers themselves hold file timestamps. Compare the binary or app hashes in BUILD_INFO, not the archive hashes.

### Verification (`scripts/verify-release.sh`)

The script checks:
- checksums;
- that the ZIP and DMG contain the identical binary;
- `codesign --verify --deep --strict`;
- the hardened runtime;
- that the entitlements are **exactly** sandbox, user-selected read-write and app-scope bookmarks;
- version, minimum macOS, icon and architecture;
- that the binary contains no local user paths;
- that no networking APIs are referenced;
- that the **packaged** copy passes its in-sandbox self-test;
- Gatekeeper's verdict on a quarantined copy, as a download would be judged.

## Code signing and notarization: what is required

| Step | Requirement | Status for 0.1.0-beta.1 |
|---|---|---|
| Ad-hoc signing (`codesign -s -`) with hardened runtime and entitlements | None | **Done.** Lets the sandbox and entitlements work and makes the signature verifiable. Gatekeeper still blocks downloaded copies |
| **Developer ID Application** certificate | Paid [Apple Developer Program](https://developer.apple.com/programs/) membership (USD 99/year), an Apple Account with two-factor authentication, and the certificate created in the developer account and installed in the login keychain | **Not available.** `security find-identity -v -p codesigning` lists 0 identities on the build Mac |
| Sign with Developer ID | `CODESIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" scripts/build-app.sh release`. Hardened runtime is already on. Add `--timestamp` (a secure timestamp is required for notarization) | Not done |
| **Notarization** | `xcrun notarytool submit FileGuard.zip --keychain-profile <profile> --wait`. Needs an App Store Connect API key or an app-specific password stored with `notarytool store-credentials`. Requires the hardened runtime, a secure timestamp, no `get-task-allow`, and Developer ID signing | Not done. `notarytool` is installed (Command Line Tools) |
| **Stapling** | `xcrun stapler staple FileGuard.app` (and the DMG), so Gatekeeper can check offline | Not done |
| Gatekeeper check | `spctl --assess --type execute -vv FileGuard.app` reports "accepted, source=Notarized Developer ID" | Currently "rejected" (expected) |
| Mac App Store | A separate distribution path: App Store provisioning, review, and an *Apple Distribution* certificate. The app already fits the sandbox model, but it isn't planned for 0.1 | Not applicable |

Until a Developer ID is available, testers open the app with **System Settings › Privacy & Security › Open Anyway** ([INSTALL.md](INSTALL.md)). On macOS 15 and later, Control-click › Open no longer bypasses Gatekeeper for un-notarized apps.

**Never claim** a build is signed with a Developer ID, notarized, on the App Store or publicly released unless that step actually succeeded.

## Publishing (requires the owner's explicit approval each time)

The prepared command is **not run** without approval:

```bash
git tag -a v0.1.0-beta.1 -m "FileGuard 0.1.0 beta 1"
git push origin v0.1.0-beta.1
gh release create v0.1.0-beta.1 --prerelease --title "FileGuard 0.1.0 beta 1" \
  --notes-file docs/RELEASE_NOTES_0.1.0-beta.1.md \
  build/dist/FileGuard-0.1.0-beta.1.dmg build/dist/FileGuard-0.1.0-beta.1.zip build/dist/SHA256SUMS build/dist/BUILD_INFO.txt
```

Before publishing:
- The repository has a licence: **MIT** (chosen by the owner, 2026-12-12).
- The working tree is clean, and BUILD_INFO shows no uncommitted changes.
- `scripts/verify-release.sh` passed on the exact artifacts.
- The release notes state the build is not notarized.

## Continuous integration

`.github/workflows/ci.yml` builds and tests on GitHub's macOS 15 runners for every push and pull request. It runs no signing or publishing steps.
- First green run: 2026-12-14 (macOS 15.8, Xcode 16.4, Swift 6.1.2): build, 242 tests, bundle and in-sandbox self-test.
- If a job fails with "not acquired by Runner", GitHub had no free macOS runner. Re-run it; it says nothing about the code.
