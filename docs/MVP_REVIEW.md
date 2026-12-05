# MVP integration review (end of Phase 6)

_Date: 2026-12-06 · Build: SwiftPM release, ad-hoc signed, sandboxed · Machine: MacBook Air M3, macOS 27.2.1, Swift 6.3.3 (Command Line Tools only)_

**Verdict: ready for a small, closed beta run from source by technical testers. Not ready for a public release.** The blockers for public release are listed at the end.

## How this review was done
1. **Automated suite:** `scripts/test.sh` → **187 tests in 30 suites, passing in 3 consecutive runs**:
   - unit tests
   - real-FSEvents integration tests in temporary folders
   - on-disk SQLite tests
   - the 100k-event benchmark
2. **Automated MVP journey (`MVPSmokeTests.fullUserJourney`).** One session through `AppModel` with the real engine, FSEvents, SQLite, investigation and incidents:
   - first launch shows onboarding, with nothing monitored
   - add a folder
   - create, rename and move a file (the spec story)
   - Activity shows it
   - Find a File by the old name
   - investigation verifies the location on disk
   - 70 files deleted → exactly one incident and one alert
   - dismiss it and ignore that location
   - pause and resume
   - restart → history, incidents and folder kept, no onboarding
3. **Sandbox self-test:** `FileGuard --self-test` → pass (FSEvents, bookmark, SQLite and checkpoint inside the sandbox).
4. **Manual visual check of the real app** (demo mode, light and dark): dashboard, activity, search, investigation inspector, folders, incidents. Screenshots are in docs/screenshots.

## Acceptance criteria by phase
| Phase | Criterion | Status | Evidence |
|---|---|---|---|
| 1 | Builds, launches, menu bar item, tests run, reproducible build, no unnecessary permissions | ✅ | `scripts/build-app.sh`; entitlements: sandbox + user-selected read-only + bookmarks only |
| 2 | Changes observed and normalized; observed vs inferred; bursts don't crash; drops reconciled and visible; no writes in monitored folders; pause/resume; disposable fixtures | ✅ | Monitoring integration suite (incl. real drops, overflow, "never writes" fingerprint) |
| 3 | History survives restarts; old names searchable; responsive at 100k; errors not silent; migrations preserve data; explicit clear | ✅ | DB suites, restart and migration tests, benchmark (≤6 ms queries idle) |
| 4 | Screens work with real data; no blocking main-thread work; responsive during bursts; monitoring controllable; empty states guide | ✅ (with notes) | Interface-model tests, visual check; ⚠ no XCUITest / VoiceOver audit (needs Xcode) |
| 5 | Rename/move scenarios reconstructed; ambiguity marked; location verified before Finder; missing ≠ deleted; evidence cited | ✅ | Investigation suites (18 + 3 real) |
| 6 | Synthetic bulk changes alert; normal activity quiet; related changes grouped; thresholds configurable; conclusions explained | ✅ | Incident suites: normal/unusual workloads, policy, service, real FSEvents, MVP journey |

## Cross-cutting checks
| Area | Result |
|---|---|
| Privacy | Only user-picked folders; metadata only; no network entitlement; database 0600 (incl. WAL/SHM); paths `.private` in logs; demo data in memory only |
| Safety | No writes inside monitored folders (tested); no automatic actions on files, apps or processes; "removed" never "deleted" (tested wording) |
| Honesty | Confidence on every event and step; gaps recorded and shown; candidates never merged; demo labelled everywhere |
| Robustness | Real FSEvents drops reconciled; queue overflow → rescan; disk-full buffered, no loss; damaged DB moved aside; unavailable folder retried |
| Performance (indicative) | Idle CPU ≈0 %; ~90–100 MB RSS (SwiftUI baseline); 10k-op burst ≈2 s idle; queries ≤6 ms at 100k events idle |

## Issues found during this review and fixed
- MVP test raced the async status stream (test-only; now waits).
- The demo incident's evidence didn't match its description (creations vs removals); demo seed fixed to consistent removal events.
- The "Mark as Reviewed" button was truncated in narrow layouts; shortened.

## Known limitations (tell beta testers)
- FileGuard cannot tell which app made a change, where a file went after leaving a folder, or whether removed data still exists elsewhere.
- Thresholds are first guesses. Expect some alerts for big legitimate operations (for example emptying a large folder into the Trash).
- The unusual-activity rule needs at least 24 h of history per folder.
- Recovery (Phase 7) and Developer Sessions (Phase 8) are not built (labelled in the app).
- Not tested yet: external, network and iCloud folders, sleep/wake, real-app save patterns beyond simulated atomic saves, very large trees (≥1M files).

## Blockers before any public release
1. **Code signing and notarization** (Developer ID) — ad-hoc builds trigger Gatekeeper warnings (Phase 10).
2. **License choice** (your decision) — the repository currently has no license.
3. **Xcode project and UI/accessibility testing** — XCUITest, a VoiceOver pass and an Accessibility Inspector audit.
4. **Real user validation** — no beta or interview results exist yet (docs/USER_VALIDATION_PLAN.md).
5. **Phase 9 hardening** — threat model, formal benchmarks, sleep/wake and external-volume reliability.
