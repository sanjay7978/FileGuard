# Beta report

## Round 0 — internal (2026-12-06)
**Who:** the developer (automated as `BetaRoundZeroTests.allTenGuideTasks`, which drives the real app model, engine, FSEvents and SQLite in a disposable copy of the practice workspace).
**Build:** 0.1.0 (beta), packaged with `scripts/package-beta.sh beta.1` → `FileGuard-0.1.0-beta.1.zip` (1.4 MB, SHA-256 `3d2eae78…2678c`).

> This is **not** external validation. It shows the guide's tasks work as written. Whether real people find FileGuard useful still needs external testers (round 1).

| # | Guide task | Result | Notes |
|---|---|---|---|
| 1 | Rename, then move into a subfolder | ✅ | "Renamed" and "Moved", both *Inferred (high)* |
| 2 | Find by the old name | ✅ | Query 0.5–2 ms; found at its new location |
| 3 | File details | ✅ | "verified just now"; 2 steps, each with evidence |
| 4 | Move to Trash (simulated as a move out) | ✅ | "Left the monitored folder"; never "deleted" |
| 5 | Save a document (Cocoa atomic write) | ✅ | Recorded as **Replaced** (as the guide says) |
| 6 | Pause, change, resume | ✅ | Pause gap closed with "1 item differed" |
| 7 | 62 files to the Trash at once | ✅ | One incident; "moved out of the folder (often to the Trash)"; one alert |
| 8 | Review the incident | ✅ | Leaves the Open list; note kept |
| 9 | Lower a threshold (10/30 s) | ✅ (after fix) | New incident uses the new threshold, and now alerts (see finding 1) |
| 10 | Quit, change while closed, reopen | ✅ | Offline create and rename recovered from FSEvents history; still found by the *first* name; incidents kept |

**Resource use for the whole session** (test process: engine + database + models; no UI): 0.30 s CPU, 36 MB peak RSS, about 2 s wall time. The sandboxed app at idle was measured earlier at ≈0 % CPU and ≈90–100 MB RSS (mostly the SwiftUI baseline).

### Findings
| # | Severity | Finding | Action |
|---|---|---|---|
| 1 | **P1** | After the user *reviewed* an incident, a new incident for the same folder and rule within 10 minutes opened **silently**: the cooldown was still running. Reviewing means "I've seen it", so the next one is new information. | **Fixed:** reviewing or dismissing resets that folder+rule cooldown (`NotificationPolicy.acknowledge`). Covered by a unit test and task 9. |
| 2 | Info | Searching "Assignment.pdf" also matches the current name "DBMS_Assignment.pdf" (it contains the text). The UI's "Previously named …" line correctly shows only the old name. | No change. The test expectation was corrected. |
| 3 | Info | The atomic save in task 5 shows as "Replaced", which may puzzle non-technical testers. | The guide already explains it; watch for it in round 1 feedback. |

## Release candidate check (Phase 10, 2026-12-08)
- **Build and packaging.** The 0.1.0-beta.1 candidate was built with `scripts/release.sh` and every verifiable check in `scripts/verify-release.sh` passed: signature, exact entitlements, identical ZIP and DMG binaries, and an in-sandbox self-test of the packaged copy. Gatekeeper rejects it, as expected for a build that isn't notarized.
- **Round 0 tasks still pass.** All 10 tasks pass on the candidate's code (`BetaRoundZeroTests`, part of the 242-test suite).
- **Test race found and fixed.** Phase 9 made processing faster, and that exposed a race in task 7: the test reviewed the incident before the last 12 removals had arrived. The test now waits for all 62 removals.
- **Installation guide updated.** On macOS 15+, an un-notarized download needs **Open Anyway** in Privacy & Security; Control-click › Open no longer works. INSTALL.md and BETA_TESTING.md say so.

## Round 1 — external testers
**Status: not started.** Needs the owner to recruit 5–10 testers (docs/BETA_PLAN.md has the invitation text, schedule, measures and exit criteria). No external results exist, and none are claimed.
