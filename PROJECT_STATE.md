# PROJECT_STATE.md

_Last updated: 2026-12-05_

## Current phase
**Phase 0 — Research & technical feasibility: COMPLETE, awaiting the user's review and explicit approval.**
Do NOT start Phase 1 until the user approves.

## Completed (Phase 0)
- Environment inspected: MacBook Air M3, macOS 27.2.1 (26B131), APFS, Swift 6.3.3, **Command Line Tools only (no Xcode)**, git 2.50.1.
- Local git repo initialized (`main`), with `.gitignore`. No remote.
- Research docs: `docs/RESEARCH.md`, `docs/COMPETITOR_ANALYSIS.md`, `docs/TECHNICAL_FEASIBILITY.md`, `docs/PRODUCT_REQUIREMENTS.md`, `docs/USER_VALIDATION_PLAN.md`, `docs/ARCHITECTURE.md` (initial), `docs/TEST_PLAN.md` (initial).
- ADRs 0001–0005 in `docs/adr/`.
- PoC `poc/fsevents-poc` (SwiftPM CLI `fgpoc`): FSEvents + snapshot reconciliation by (dev, inode), confidence labels, pending-removal grace, gap detection + rescan, checkpoints with FSEvents UUID, 28 automated scenarios.

## In progress
- None.

## Pending (next phase, needs approval)
- Phase 1 — project foundation (see MASTER_SPEC §9). **Prerequisite: the user installs Xcode.**

## Important design decisions
- ADR-0001: FSEvents as trigger + state reconciliation as truth.
- ADR-0002: identity = (device, inode); confidence labels; "removed" ≠ deleted.
- ADR-0003 (proposed): sandboxed, user-selected read-only folders + bookmarks; needs a spike.
- ADR-0004: PoC is a disposable SwiftPM CLI.
- ADR-0005: `poc/` and `docs/MASTER_SPEC.md` added to the layout.

## Key findings to carry forward
- Real `UserDropped|MustScanSubDirs` drops occur with bursts of ≥2k deletes. Rescan is a normal path: keep the callback cheap and use a bounded queue.
- Atomic saves change the inode. Test `docID` in Phase 2. The `UF_TRACKED` header note is an open risk (R3).
- Directory renames give no child events. Case-only renames need an exact-name check.
- FSEvents gives no process attribution and no destination for moves out of scope.

## Known bugs / tech debt (PoC only; not carried into the app)
- Snapshot subtree lookup is O(n) (needs an indexed prefix query).
- Pending removals are force-finalized on stop (not persisted in the checkpoint).
- `transient` events and the "replaced + moved elsewhere in the same batch" edge case are lightly handled.
- `fileID` matching in transient detection compares the inode only (not the device).

## Open questions for the user
- Which products did "Chronos" and "Retrace" refer to? (Not identified with confidence.)
- Approve installing Xcode (required for Phase 1).

## Next exact step
Wait for the user's approval of Phase 0. Then Phase 1, step 1: verify the Xcode version and run a sandbox + security-scoped bookmark + FSEvents spike (risk R7).

## Last verified build/test results
- 2026-12-05: `swift build -c release` → **Build complete, 0 warnings** (Swift 6.3.3).
- 2026-12-05: `fgpoc scenarios` → **27 passed, 0 failed, 1 informational**, repeated 4×. Peak RSS ~12–13 MB.
- 2026-12-05: idle 60 s on 10,101 items → 0.02 s CPU, ~6.6 MB RSS.
