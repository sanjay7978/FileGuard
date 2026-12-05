# Test plan

> Initial version (Phase 0). Expanded in each phase. All automated filesystem tests use fresh `mkdtemp` folders with synthetic files. Never Desktop, Documents, Downloads, real repositories or personal data.

## Phase 0 (executed)
`poc/fsevents-poc`: `fgpoc scenarios`. It runs 28 controlled scenarios (S01–S28) covering create, modify, rename, move, copy, clone, delete, atomic replacement, duplicate names, Unicode, nested folders, symlinks, hard links, rapid repeated changes, 2,000-file bursts, move in/out of scope, metadata, case-only rename, inode reuse probe, restart from checkpoint and (simulated) dropped events. Results: `poc/results/scenario-results.md`.

## Phase 1 (executed)
`scripts/test.sh` → 41 tests in 10 suites (Swift Testing):
- **FileGuardTests**: domain models (confidence ordering, "removed" never worded as deleted, JSON round-trip, status symbols/titles), AppConfiguration (demo flag, data-dir containment incl. prefix trap), errors, SettingsStore (isolated defaults suite, clamping, reset), InMemoryHistoryStore (newest-first paging, invalid paging, capacity eviction), Broadcast (replay, fan-out, finish, bounded buffer), monitoring services (inactive honesty, demo marking, pause, ticker), AppEnvironment selection, AppModel (status, event flow into history, idempotent start, pause/resume, clear history, bounded recent list).
- **FileGuardIntegrationTests** (temp folders only): data directory created 0700 + idempotent, typed failure when blocked, security-scoped bookmark follows a renamed folder (with and without security scope), deleted-folder bookmark → typed error, workspace cleanup.
- **UI tests:** not possible without Xcode (ADR-0006). Manual launch checklist in PROJECT_STATE.md.

## Phase 2 (executed)
`scripts/test.sh` → **99 tests in 18 suites, all passing** (98-test suite passed 3 consecutive full runs before the measurement test was added; final run 99/99).
- **EventNormalizer (33, fake filesystem, deterministic):** create/modify/metadata, rename, move, the spec example across batches, rename+move in one batch, cross-batch move within grace, unlink and move-out wording, move-in, item returns, atomic save with/without temp, clone, hard link, folder rename/delete/new-with-contents, no duplicates for scanned-then-evented folder contents, case-only rename, NFC/NFD + CJK/emoji, same name in different folders, duplicate events/reprocessing, transient, create-then-rename, exclusions, symlinks, dropped-event rescan, RootChanged/HistoryDone, unreadable folder, rebaseline, out-of-root events.
- **SnapshotStore/ExclusionRules/flags/checkpoint usability (9).**
- **Path canonicalization regression (1):** `/private/var` vs `/var`.
- **Real FSEvents integration (11 + 1 measurement, temp folders, serialized):** basic ops, atomic save + folder rename, 5,000-file burst (real drops reconciled), forced queue overflow (slow consumer + capacity 1), pause/resume gap, restart from checkpoint with history replay, pending removal persisted, root removed → unavailable → recovers, unreadable subfolder, symlink + exclusions, no writes inside folder, measurements.
- **MonitoringEngine (2):** add-folder validation (duplicate, nested, contains data dir, `/`, missing) and persistence of folders and pause across engine restarts.
- **Sandbox self-test:** `build/FileGuard.app/Contents/MacOS/FileGuard --self-test` → pass.

## Unit tests (Phase 3+, deterministic)
- Normalizer: synthetic raw batches + fake stat results → expected normalized events (port S01–S28 as table-driven tests that don't depend on timing).
- Identity matching: hard links, ambiguous candidates, inode reuse, case-only rename, NFC/NFD.
- Checkpoint validation: UUID mismatch, IDs wrapped, `RootChanged`.
- Database: migrations (old schema fixtures → new), batch insert, search by historical name, retention.

## Integration tests (async filesystem)
- Real FSEvents in temp folders with bounded timeouts (≤20 s) and quiet-period synchronization (as in the PoC harness).
- Bursts (10k), interrupted monitoring, app restart, permission denial (chmod 000 folder), folder removal, `RootChanged`.

## Manual tests
- Finder: rename, drag-move, Move to Trash, Duplicate. TextEdit/Pages save. External drive unplug. Sleep/wake. iCloud Drive placeholder folder.

## Performance tests (Phase 9)
- Idle CPU over 10 min, RSS while monitoring 100k files, burst handling, search latency on 100k synthetic events. Record hardware and method.

## Security tests (Phase 9)
- Symlink escape, path traversal in restore destinations, destination race (TOCTOU), log redaction review, no network connections (verify with Little Snitch/`nettop` or the sandbox network entitlement being absent).

## Regression tests
- Every fixed bug gets a scenario or unit test before the fix is merged.
