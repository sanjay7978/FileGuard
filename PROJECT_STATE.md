# PROJECT_STATE.md

_Last updated: 2026-12-05_

## Current phase
**Phase 2 — File monitoring engine: COMPLETE, awaiting the user's review and explicit approval.**
Do NOT start Phase 3 until the user approves.

Public repo: https://github.com/sanjay7978/FileGuard. Phases 0–1 are pushed. Phase 2 was committed and pushed on 2026-12-05. Commits carry no Claude attribution (see AGENTS.md → Git conventions).

## Completed
- **Phase 0:** research, feasibility, PoC (`poc/fsevents-poc`), ADRs 0001–0005.
- **Phase 1:** SwiftPM app foundation (ADR-0006), 41 tests.
- **Phase 2:**
  - `FSEventStreamSource`: one stream per folder, minimal callback, bounded `AsyncStream` (1,024 batches), overflow flag.
  - `FolderMonitor` actor: ordered single consumer; baseline scan with startup-race handling; per-stream checkpoints validated by the FSEvents database UUID; verification rescan after history replay; overflow → rescan + gap; RootChanged/missing → unavailable + 15 s retry; pause/resume (ADR-0008); safe shutdown that drains the queue and keeps pending removals.
  - `EventNormalizer`: pure value type over `FileSystemProbe`; identity (device+inode) correlation; renames, moves, atomic saves, hard links, folder renames/deletes, contents of new folders get per-item events; pending-removal grace; honest removal wording; gaps carry reconciled counts.
  - `SnapshotStore` (parent and identity indexes), `SnapshotScanner` (no symlink following, exclusions), `ExclusionRules` (fnmatch names + relative paths; macOS housekeeping by default).
  - `MonitoringEngine`: folder add/remove with validation (no `/`, no overlap, never FileGuard's data dir); bookmarks with long-lived access and stale/moved refresh; persists folders and the pause flag; writes history before notifying; gaps kept (bounded) and broadcast; aggregate status.
  - App: Add Folder (NSOpenPanel), folder list with state and Stop Monitoring, gaps section, safe shutdown on quit, entitlements `user-selected.read-only` + `bookmarks.app-scope`, `--self-test`.
  - Docs: `docs/MONITORING_ACCURACY.md` (limitations), ADR-0007, ADR-0008, ARCHITECTURE pipeline, TEST_PLAN, AGENTS rules, README, CHANGELOG.

## Bugs found and fixed during Phase 2 (by tests)
1. **`URL.resolvingSymlinksInPath()` strips `/private`**, so all events were discarded as out of scope. Fixed with `canonicalPath()` (realpath) everywhere; regression test added.
2. **Consumer self-await deadlock** when the root changed (handle → stopSource → await own task). Fixed with `stopSource(fromConsumer:)`.
3. **Contents of new folders had no individual events** (about 1,700 of 5,000 burst files). Fixed per ADR-0008 §2.

## Known limitations / tech debt
- Checkpoints are whole-file binary plists (≈4.4 MB per 20k items) rewritten every 15 s when dirty. Phase 3 moves to SQLite with incremental writes.
- History is in memory (`InMemoryHistoryStore`) until Phase 3. Gaps are not persisted across launches yet.
- One FSEvents stream per folder. Per-volume streams may be worth it with many folders (Phase 9).
- Directory-move descendant matching is O(items in the moved subtree × new entries); fine so far, revisit for huge trees.
- Document IDs (docID) for identity across atomic saves are not used yet (risk R2/R3).
- Not tested: external/removable and network volumes, iCloud/File Provider folders, sleep/wake, 100k+ item trees, a folder picked through the panel under the sandbox (needs a manual check; the in-sandbox self-test covers the container only).
- Dashboard is minimal; the full UI is Phase 4. App memory is ~90–100 MB (SwiftUI baseline; Phase 9).

## Open questions for the user
- Which products did "Chronos" and "Retrace" refer to?
- Install Xcode before Phase 4 (UI tests, app icon, archives).
- License choice (before any release).

## Next exact step
Wait for approval of Phase 2. Then Phase 3: review/adopt GRDB.swift (dependency + license review), schema and migrations, move history, checkpoints, gaps and folders into SQLite.

## Last verified build/test results (2026-12-05, MacBook Air M3, macOS 27.2.1, Swift 6.3.3, CLT only)
- `swift build -c release` (clean): **0 warnings, 0 errors**. Test build: 0 warnings.
- `scripts/test.sh`: **99 tests in 18 suites passed** (≈9.5 s). The previous 98-test suite passed 3 consecutive runs.
- `scripts/build-app.sh`: signed ad-hoc, hardened runtime, entitlements: app-sandbox, files.user-selected.read-only, files.bookmarks.app-scope.
- `FileGuard --self-test` (sandboxed): **pass**: bookmark ok; created/renamed/moved/removed all detected.
- Measurements: 5k creates + 5k deletes ≈2.0–2.3 s with up to 7 real drops reconciled; baseline scan of 20,101 items 0.14 s; checkpoint 4.4 MB (save 0.12 s / load 0.25 s); app idle 0.00 s CPU over 30 s, ~90–100 MB RSS.
- Phase 0 PoC unchanged.
