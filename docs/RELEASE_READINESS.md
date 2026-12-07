# Release readiness report — FileGuard 0.1.0 beta 1

_Date: 2026-12-08. Phase 10. Prepared from what was actually run on the build Mac (MacBook Air M3, macOS 27.2.1, Swift 6.3.3, Command Line Tools). **Nothing has been published.** No tag, no GitHub release, no uploaded artifacts._

## Verdict

| Distribution | Ready? | Why |
|---|---|---|
| **Closed beta** (DMG or ZIP sent to 5–10 known testers) | **Ready once the owner approves**, and once a licence is chosen if the source or binaries are shared publicly | Artifacts built and verified; installation guide and beta kit ready; no known critical security or data-loss issue |
| **Public pre-release on GitHub** (`--prerelease`) | **Ready to run on approval**, after the checklist below | Needs a licence, a clean-commit rebuild, and the owner's go-ahead |
| **Public 1.0 / general audience** | **Not ready** | Not notarized (needs an Apple Developer ID); no external beta results yet; memory above target for very large folders |

## Acceptance criteria (spec §9, Phase 10)

| Criterion | Status | Evidence |
|---|---|---|
| Installation instructions work | **Partly verified** | Verified:<ul><li>the DMG mounts and has an Applications link;</li><li>ZIP and DMG hold identical binaries;</li><li>the packaged app passes its in-sandbox self-test from the extracted copy;</li><li>build-from-source works from a clean copy in another folder (self-test pass, byte-identical binary).</li></ul>Not verifiable by me: the first-launch **Open Anyway** step needs a person at the Mac. Gatekeeper's verdict on a quarantined copy ("rejected", as documented) was checked |
| Core workflows pass acceptance testing | **Met (internal)** | All 10 beta-guide tasks pass on the real engine (`BetaRoundZeroTests`); the full suite of 242 tests passes inside `scripts/release.sh` |
| Release artifacts are verified | **Met** | `scripts/verify-release.sh`: checksums, strict signature, hardened runtime, exact entitlements, version and icon, arm64, no local paths (raw bytes + symbol table), no networking APIs, packaged self-test |
| Beta feedback and limitations are documented | **Limitations: met. Feedback: internal only** | BETA_REPORT (round 0 plus release-candidate check); external round 1 has not happened (owner recruits testers) |
| No known critical security or data-loss issues remain | **Met** | SECURITY_REVIEW: the one high finding is fixed; a release-prep privacy leak (build paths in the binary) is fixed and now checked |
| README accurately reflects implemented features | **Met** | Rewritten in Phase 10: every claim is linked to docs or measurements; limitations stated; nothing unverified claimed |

## Artifacts (local, `build/dist/`; not uploaded)

| File | Size | SHA-256 |
|---|---|---|
| `FileGuard-0.1.0-beta.1.dmg` | 3.1 MB | `d225efacc10e78a6c2cf9100216fed8e4c40eb5b89f8783262eadfef3443d335` |
| `FileGuard-0.1.0-beta.1.zip` | 2.8 MB | `a0c4315dbca090baed99a19b0190b0d99054546c5788bb896789d445cdd197ec` |
| App binary (inside both) | — | `1a09f1502e5a763d674cb07ec14a2cf516c547393c459970b91a4182648c1ed8` |

`BUILD_INFO.txt` records: version 0.1.0 (1), label beta.1, Swift 6.3.3, SDK 26.5, arm64, signature `adhoc`, notarized **no**, source **`f1a869d` (clean)**.

Rebuilt from the committed source by the owner on 2026-12-08. The app binary hash is identical to the earlier pre-commit build, which confirms that builds are reproducible. Only the archive hashes changed, because the archives contain timestamps.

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
- **CI:** `.github/workflows/ci.yml` builds and tests on macOS 15 runners, with no publishing step. **Not yet run:** it runs on GitHub only after a push. The runners' Swift 6.0/6.1 toolchain has not been tried, so the first run may need adjustments.
- **Screenshots:**
  - New: Developer Sessions and Recovery, captured with `--capture-screenshots` (demo data only).
  - The window-chrome capture limitation: offscreen rendering omits the translucent sidebar and toolbar, so these are content-area crops. The earlier real-window screenshots are kept for the other screens.
- **UI fixes found while capturing:** the Folders bottom cards clipped their text; report tiles were uneven.
- **Privacy fix:** absolute build paths in the release binary (R1 in SECURITY_REVIEW).

## Owner actions needed (none of these can be done by Claude)

1. **Choose a licence.** The spec requires your approval. Options:
   - **MIT**: simplest and permissive; a good fit for a portfolio project.
   - **Apache-2.0**: permissive, with an explicit patent grant.
   - **GPL-3.0**: copyleft, so derivatives must stay open.

   My recommendation is **MIT**, unless you want the patent grant (Apache-2.0) or copyleft (GPL-3.0). Until a licence is added, the code is "all rights reserved".
2. **Approve publishing** (each time):
   - pushing the Phase 10 commit, which also activates CI;
   - creating the tag and GitHub pre-release with the commands in docs/RELEASE.md;
   - sending the DMG to testers.
3. **Enable private vulnerability reporting** in the GitHub repository settings (Security › Private vulnerability reporting). SECURITY.md points to it.
4. **Confirm the response times** stated in SECURITY.md (acknowledge within 7 days; plan within 30 days), or tell me to change them.
5. **Recruit 5–10 beta testers.** The invitation, schedule, measures and exit criteria are in docs/BETA_PLAN.md.
6. **Optional, for a public 1.0:** join the Apple Developer Program, create a Developer ID Application certificate and notarytool credentials; then signing and notarization can be added to `scripts/release.sh`.
7. **Optional:** take real-window screenshots of the new screens (`open -n build/FileGuard.app --args --demo`, then ⇧⌘4 and Space), to replace the content-area crops.

## Known limitations carried into the beta

- No process attribution (by design, ADR-0016).
- No visibility after a file leaves a monitored folder.
- Versions only capture content after observed changes.
- Memory is above 100 MB for very large folders (about 1.3 MB per 1,000 items) or while the main window is open.
- Real sleep/wake, permission revocation in System Settings, a real `kill -9`, and multi-day runs have not been exercised.
- Not notarized. arm64 only.
