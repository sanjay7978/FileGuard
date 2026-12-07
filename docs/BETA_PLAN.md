# Closed beta plan (beta.1)

**Goal:** learn whether FileGuard helps real people find files and trust its alerts before public release. This beta is not a launch.

## Status
| Step | Status |
|---|---|
| Beta build tooling (`scripts/release.sh beta.1` → verified DMG + ZIP + SHA256SUMS + BUILD_INFO) | ✅ ready (Phase 10) |
| Installation guide for testers (docs/INSTALL.md, incl. "Open Anyway" for the un-notarized build) | ✅ ready (Phase 10) |
| Tester guide (docs/BETA_TESTING.md) | ✅ ready |
| Feedback channels (GitHub issue forms: bug, alert feedback, usability) | ✅ ready (go live with the next push) |
| Internal round 0 (all 10 guide tasks on the real engine) | ✅ done — see docs/BETA_REPORT.md |
| Recruit 5–10 external testers | ⏳ **owner action** — Claude cannot contact people |
| External round 1 (2 weeks) | ⏳ not started — no external results exist yet |

## Testers (target 5–10)
- 3–4 students (assignments, cloud-synced folders)
- 2–3 developers who use AI coding tools
- 1–2 people with large photo or media folders
- Must have macOS 15+ on Apple silicon. No need to build from source: the DMG works after one "Open Anyway" (the build isn't notarized; see docs/INSTALL.md)

## Invitation (for the owner to send)
> Hi! I'm building FileGuard, a privacy-first Mac app that records what happens to files in folders you choose (renames, moves, deletions), helps you find a file by any old name, and alerts you when lots of files change at once. Monitoring never reads file contents (optional versions do, only if you turn them on), and nothing is ever uploaded. Would you try an early beta for two weeks? It takes about 15 minutes to set up and try 10 short tasks; after that it just runs. Guide: https://github.com/sanjay7978/FileGuard/blob/main/docs/BETA_TESTING.md

## Schedule
| Day | What |
|---|---|
| 0 | Send the DMG + SHA256SUMS, docs/INSTALL.md and the guide (only after the owner approves distributing the build) |
| 1–2 | Testers do the 10 tasks and report blockers |
| 3–13 | Normal use. Collect alert feedback (false alarms or misses) |
| 14 | Short questionnaire (USER_VALIDATION_PLAN.md › Beta validation) and optional 15-minute call |

## What we measure
- Task success and time for tasks 1–3 (find a renamed or moved file in under 30 s).
- Comprehension: does "Removed from folder" read as "not necessarily deleted"? (questionnaire)
- False alarms per tester per week (target < 1), and missed alerts.
- CPU and memory as seen by testers (Activity Monitor), plus any crash.

## Triage
- **P0** (data safety, crash, wrong "verified" location, anything deleted or changed): fix before any further distribution.
- **P1** (wrong or confusing conclusions, noisy alerts): fix in beta.2.
- **P2** (polish): backlog.
- Threshold changes are recorded in ADR-0013 with the feedback that motivated them.

## Exit criteria
No open P0; ≥80 % task success; false alarms < 1 per tester per week; testers say they trust the "observed vs inferred" labels.

## Privacy
Testers' data never leaves their Mac. Issue forms ask for generic descriptions, not file names. Diagnostics commands exclude private paths.
