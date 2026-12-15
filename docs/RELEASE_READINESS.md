# Release readiness report — FileGuard 0.1.0 beta 1

_Date: 2026-12-08. Phase 10. Prepared from what was actually run on the build Mac (MacBook Air M3, macOS 27.2.1, Swift 6.3.3, Command Line Tools). **Nothing has been published.** No tag, no GitHub release, no uploaded artifacts._

## Verdict

**Published as a GitHub pre-release on 2026-12-15:** https://github.com/sanjay7978/FileGuard/releases/tag/v0.1.0-beta.1

- **Tag:** `v0.1.0-beta.1` → `1c35789` (CI green on that commit).
- **Assets:** DMG, ZIP, SHA256SUMS and BUILD_INFO.
- **Verification:** the published assets were downloaded again and passed `scripts/verify-release.sh`.

| Distribution | Status | Notes |
|---|---|---|
| **GitHub pre-release** | **Published** | Marked pre-release, not notarized (stated in the release notes and INSTALL.md) |
| **Closed beta with testers** | **Ready**; testers still to be recruited by the owner | Share the release link, docs/INSTALL.md and docs/BETA_TESTING.md |
| **Public 1.0 / general audience** | **Not ready** | Needs notarization (an Apple Developer ID) and an external beta; memory is above target for very large folders |

## Beta 2 (2026-12-15)

**Published:** https://github.com/sanjay7978/FileGuard/releases/tag/v0.1.0-beta.2
- **Tag:** `v0.1.0-beta.2` → `6f898fc` (CI green on that commit).
- **Version:** 0.1.0, build 2.
- **Change from beta 1:** lower memory and CPU for large folders (docs/PERFORMANCE.md).
- **Verification:** the published assets were downloaded again and passed `scripts/verify-release.sh`.

| File | SHA-256 |
|---|---|
| `FileGuard-0.1.0-beta.2.dmg` | `82cf5ce9e1c869cbe02f15d0f5cc1e2c03cac2f5b461e8009df9a4a0bb35f8de` |
| `FileGuard-0.1.0-beta.2.zip` | `ef8bda4b0c8c455766274b547503c46eb5820ae10c625a49c50a52700f0969aa` |
| App binary | `75382c65dc9c43bbf3148aede619d2129a06e4240fa0bc4acf9d23472362f170` |

The beta 1 details below are kept for the record.

## Acceptance criteria (spec §9, Phase 10)

| Criterion | Status | Evidence |
|---|---|---|
| Installation instructions work | **Partly verified** | Verified:<ul><li>the DMG mounts and has an Applications link;</li><li>ZIP and DMG hold identical binaries;</li><li>the packaged app passes its in-sandbox self-test from the extracted copy;</li><li>build-from-source works from a clean copy in another folder (self-test pass, byte-identical binary).</li></ul>Not verifiable by me: the first-launch **Open Anyway** step needs a person at the Mac. Gatekeeper's verdict on a quarantined copy ("rejected", as documented) was checked |
| Core workflows pass acceptance testing | **Met (internal)** | All 10 beta-guide tasks pass on the real engine (`BetaRoundZeroTests`); the full suite of 242 tests passes inside `scripts/release.sh` |
| Release artifacts are verified | **Met** | `scripts/verify-release.sh`: checksums, strict signature, hardened runtime, exact entitlements, version and icon, arm64, no local paths (raw bytes + symbol table), no networking APIs, packaged self-test |
| Beta feedback and limitations are documented | **Limitations: met. Feedback: internal only** | BETA_REPORT (round 0 plus release-candidate check); external round 1 has not happened (owner recruits testers) |
| No known critical security or data-loss issues remain | **Met** | SECURITY_REVIEW: the one high finding is fixed; a release-prep privacy leak (build paths in the binary) is fixed and now checked |
| README accurately reflects implemented features | **Met** | Rewritten in Phase 10: every claim is linked to docs or measurements; limitations stated; nothing unverified claimed |

## Published artifacts (release v0.1.0-beta.1)

| File | Size | SHA-256 |
|---|---|---|
| `FileGuard-0.1.0-beta.1.dmg` | 3.1 MB | `3985152bf7883c5353932f07d7d2f7e1f21d684d28fc0e4462f2769db26ded0e` |
| `FileGuard-0.1.0-beta.1.zip` | 2.8 MB | `df3f31832dda82dcf3ba7fd2f5efd31da5a219c40909e8396e8b615d15d1b54d` |
| App binary (inside both) | — | `c550dc49223d7e0266a47f5d3c57c21feda3d04ced7b6a405a95c79d33da4886` |

`BUILD_INFO.txt` records: version 0.1.0 (1), label beta.1, Swift 6.3.3, SDK 26.5, arm64, signature `adhoc`, notarized **no**, source **`1c35789` (clean)**, which is the tagged commit. Earlier candidates had different binary hashes because the source changed afterwards (licence line, Swift 6.1 fix).

## Code signing and notarization (investigated; see docs/RELEASE.md)

- **Done:**
  - ad-hoc signature with the hardened runtime and the three intended entitlements; `codesign --verify --deep --strict` passes.
  - Reproducible builds: byte-identical binaries across clean builds and across checkout folders.
- **Not possible on this Mac yet:**
  - `security find-identity -v -p codesigning` lists **0 identities**.
  - Developer ID signing and notarization require a paid **Apple Developer Program** membership (USD 99/year), a *Developer ID Application* certificate, and `notarytool` credentials (installed; not configured).
  - The exact commands are in docs/RELEASE.md.
- **Effect for testers:** Gatekeeper rejects downloaded copies ("rejected" verified). They open the app once via **System Settings › Privacy & Security › Open Anyway**; on macOS 15+, Control-click › Open no longer works.
- **Not claimed:** Developer ID signing, notarization, the App Store, or a public release. None of these has happened.

## Done in Phase 10

- **App icon:** generated reproducibly by `scripts/make-icon.swift`; bundled; shown in the README.
- **Onboarding:** accurate about versions (contents are read only if you opt in); adds first-folder advice and explains the menu bar.
- **Docs:**
  - INSTALL.md: install, first launch on macOS 15+, demo mode, update, uninstall, build from source, troubleshooting.
  - Professional README.
  - RELEASE.md: versioning, reproducible builds, signing and notarization requirements, the prepared but un-run publishing commands.
  - Release notes draft.
  - RESUME.md: accurate project descriptions.
  - SECURITY.md: supported versions, scope, response targets.
  - Changelog release section.
- **Release tooling:**
  - `scripts/release.sh`: clean build → tests → bundle → self-test → ZIP and DMG → SHA256SUMS and BUILD_INFO → verify.
  - `scripts/verify-release.sh`.
  - Reproducible-build flags.
- **CI:** `.github/workflows/ci.yml` builds and tests on macOS 15 runners, with no publishing step.
  - **Green since 2026-12-14** on macOS 15.8, Xcode 16.4, Swift 6.1.2.
  - Getting there needed four fixes for the older toolchain and slower machines: `SQLBindable` made `Sendable`, two test expressions split, an empty-array fix in `test.sh`, and the real 1.0 s removal grace used on CI.
- **Screenshots:**
  - New: Developer Sessions and Recovery, captured with `--capture-screenshots` (demo data only).
  - The window-chrome capture limitation: offscreen rendering omits the translucent sidebar and toolbar, so these are content-area crops. The earlier real-window screenshots are kept for the other screens.
- **UI fixes found while capturing:** the Folders bottom cards clipped their text; report tiles were uneven.
- **Privacy fix:** absolute build paths in the release binary (R1 in SECURITY_REVIEW).

## Owner decisions and actions

**Done (2026-12-12 to 12-14):**
- **Licence:** MIT (owner's choice). `LICENSE` added; README, Info.plist and the DMG include it.
- **Publishing approved:** the owner asked for everything needed to complete the release ("choose mit and do whatever needed to complete this").
- **Private vulnerability reporting:** turned on for the repository through the GitHub API (`enabled: true`).
- **Response times in SECURITY.md** (acknowledge within 7 days; plan within 30 days): kept as written. Tell me if you want different ones.

**Still needed (not possible from here):**
1. **Recruit 5–10 beta testers.** The invitation, schedule, measures and exit criteria are in docs/BETA_PLAN.md. The pre-release link can be shared with them.
2. **Optional, for a public 1.0:** join the Apple Developer Program, create a Developer ID Application certificate and notarytool credentials; then signing and notarization can be added to `scripts/release.sh`.
3. **Optional:** take real-window screenshots of the new screens to replace the content-area crops.

## Known limitations carried into the beta

- No process attribution (by design, ADR-0016).
- No visibility after a file leaves a monitored folder.
- Versions only capture content after observed changes.
- Memory is above 100 MB for very large folders (about 1.3 MB per 1,000 items) or while the main window is open.
- Real sleep/wake, permission revocation in System Settings, a real `kill -9`, and multi-day runs have not been exercised.
- Not notarized. arm64 only.
