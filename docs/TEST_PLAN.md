# Test plan

> Initial version (Phase 0). Expanded in each phase. All automated filesystem tests use fresh `mkdtemp` folders with synthetic files. Never Desktop, Documents, Downloads, real repositories or personal data.

## Phase 0 (executed)
`poc/fsevents-poc`: `fgpoc scenarios`. It runs 28 controlled scenarios (S01–S28) covering create, modify, rename, move, copy, clone, delete, atomic replacement, duplicate names, Unicode, nested folders, symlinks, hard links, rapid repeated changes, 2,000-file bursts, move in/out of scope, metadata, case-only rename, inode reuse probe, restart from checkpoint and (simulated) dropped events. Results: `poc/results/scenario-results.md`.

## Phase 1 (executed)
`scripts/test.sh` → 41 tests in 10 suites (Swift Testing):
- **FileGuardTests**: domain models (confidence ordering, "removed" never worded as deleted, JSON round-trip, status symbols/titles), AppConfiguration (demo flag, data-dir containment incl. prefix trap), errors, SettingsStore (isolated defaults suite, clamping, reset), InMemoryHistoryStore (newest-first paging, invalid paging, capacity eviction), Broadcast (replay, fan-out, finish, bounded buffer), monitoring services (inactive honesty, demo marking, pause, ticker), AppEnvironment selection, AppModel (status, event flow into history, idempotent start, pause/resume, clear history, bounded recent list).
- **FileGuardIntegrationTests** (temp folders only): data directory created 0700 + idempotent, typed failure when blocked, security-scoped bookmark follows a renamed folder (with and without security scope), deleted-folder bookmark → typed error, workspace cleanup.
- **UI tests:** not possible without Xcode (ADR-0006). Manual launch checklist in PROJECT_STATE.md.

## Unit tests (Phase 2+, deterministic)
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
