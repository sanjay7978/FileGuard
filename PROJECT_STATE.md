# PROJECT_STATE.md

_Last updated: 2026-12-05_

## Current phase
**Phase 5 — File investigation engine: COMPLETE, awaiting the user's review and explicit approval.**
Do NOT start Phase 6 until the user approves. Phases 0–5 are pushed (Phase 5 on 2026-12-06).

### Phase 5 summary
- `InvestigationEngine` (Core/Investigation) → `Investigation`:
  - steps from the file's own events plus folder renames/moves that carried it (cited by event); path history
  - `LocationVerdict` verified by path **and** identity (or found elsewhere via the snapshot)
  - findings: history start, origin/fate unknown, gaps, uncertain steps, atomic saves, copies, hard links, reused identifier, retention-lost history, location checks
  - related candidates, never merged: continued in / came from another monitored folder, possible cross-volume match (name + size), probably the same file returning, reused identifier, hard link, same name, temporary save file
  - evidence-only summary
- Search: known path (current or former), extension, time window, in addition to current/former name, folder and include-removed.
- UI: the inspector is now an investigation (verdict card with verified-only Show in Finder, summary, things to know, where it has been, what happened with expandable evidence, possibly related → click to investigate, details). Find a File has path, extension and "seen" filters. Activity context menu: "Investigate File".
- Docs: ADR-0012, ARCHITECTURE (Phase 5 section), MONITORING_ACCURACY (investigation limits), TEST_PLAN, AGENTS rule, README, CHANGELOG, ROADMAP.

### Issues found and fixed during Phase 5
- An atomic save's temp file shares the new content's identity and was misread as a hard link; merged temp files are now classified first.
- A file leaving and later returning by a move was labelled "reused identifier"; it is now "probably the same file returning" (low confidence, kept separate).
- `record_paths` is WITHOUT ROWID (no `rowid` tie-break); ordering uses (first_seen_at, path).

### Known limitations (Phase 5)
- Candidate windows are fixed (120 s for cross-folder and cross-volume matches; ±2 s to find a folder event).
- A file removed together with its folder has no event of its own, so its verdict is "how it disappeared is unknown" (the folder's own investigation shows the removal).
- Path-history ordering ties (same timestamp) are broken by path text.
- Visual check of the new inspector is still pending: the app window couldn't be captured while the user's Space was a full-screen app.
- Benchmarks re-run under heavy unrelated load (ffmpeg ≈360% CPU) were 3–5× slower but still far inside targets; the Phase 3 idle-machine numbers remain the reference.

## Completed
- **Phase 0:** research, feasibility, PoC, ADRs 0001–0005.
- **Phase 1:** SwiftPM app foundation (ADR-0006).
- **Phase 2:** FSEvents monitoring engine (ADR-0007/0008, docs/MONITORING_ACCURACY.md).
- **Phase 3:**
  - Dependency review → system SQLite 3.54 (FTS5 trigram verified) with an in-house wrapper; **zero third-party dependencies** (ADR-0009).
  - Schema v1 with every spec table plus `record_paths`, `name_index` (FTS5) and `snapshot_entries`; indexes on paths, names, identity and time; `Migrator` (forward-only, transactional, refuses newer schemas).
  - `FileGuardDatabase` actor:
    - transactional batch appends that maintain file records across renames, moves, folder renames, atomic saves and removals (ADR-0010);
    - search by current OR former name (case- and Unicode-insensitive);
    - event filters and pagination; per-file history;
    - incremental checkpoints, refused while writes are pending; persisted gaps, folders (soft delete) and settings;
    - retention by age and size; clear history with VACUUM;
    - `quick_check` at open, damaged-file recovery, `integrity_check`, maintenance;
    - a disk-full retry buffer, with overflow recorded as a gap.
  - Engine integration: the database is the source of truth for folders, the pause flag, gaps and checkpoints; hourly retention and maintenance; storage-failure status; one-time import of the Phase 2 `folders.json`.
  - App: history loads at launch (survives restarts), dashboard search by current or former name, Settings for max history size and stored stats, recovery/unavailable banners.
  - Self-test now also verifies SQLite persistence, search and checkpoints inside the sandbox.
  - Docs: docs/DATABASE.md (schema, migrations, benchmarks), ADR-0009, ADR-0010, ARCHITECTURE, TEST_PLAN, AGENTS rules, README, CHANGELOG.

## Issues found and fixed during Phase 3
- SQLite `-wal`/`-shm` files were created 0644 (readable by other local users; mitigated by the 0700 data folder). The database file is now created 0600 before opening, so its side files inherit that. A test asserts all three are owner-only.
- A weakened test assertion I had written (`|| true`) was caught in review and replaced with the exact expected count.

## Known limitations / tech debt
- One SQLite connection (actor) serves reads and writes; reads wait behind large writes. Measured queries take ≤6 ms; add a read-only connection if Phase 4 needs it.
- Insert throughput is about 24k events/s (record maintenance per event). Sufficient for observed bursts; revisit in Phase 9.
- Retention runs hourly: between runs the database can exceed the cap by one hour of activity.
- `searchFiles` for <3 characters scans `record_paths` (5 ms at 100k events; it grows linearly).
- Event `text` filter uses LIKE scans; fine at 100k, revisit at millions.
- Incidents, recovery and developer-session tables exist but are unused until Phases 6–8.
- Still not tested: external/network/iCloud volumes, sleep/wake, real-app saves (from Phase 2).
- Full Xcode still not installed (needed before Phase 4 UI tests, app icon, archives).

## Open questions for the user
- Which products did "Chronos" and "Retrace" refer to?
- Install Xcode before Phase 4.
- License choice (before any release).

## Next exact step (after approval)
Phase 6 — Smart protection and anomaly detection (rule-based incidents: bulk removals/renames/modifications, sliding windows, thresholds, notifications with cooldowns, dismissal, explained evidence) — the first usable MVP.

## Previous next step
Wait for approval of Phase 3. Then Phase 4 (native UI: onboarding, dashboard, activity, search, file details, folders, settings), built on the Phase 3 query APIs.

## Last verified build/test results (MacBook Air M3, macOS 27.2.1, Swift 6.3.3, CLT only)
- **Phase 5 (2026-12-06):** `swift build` 0 warnings; `scripts/test.sh` **160 tests in 24 suites passed**.
- **Phase 4:** clean release build **0 warnings**; `scripts/test.sh` **138 tests in 22 suites passed, 3 consecutive runs**; `--self-test` pass; real app checked in demo mode, dark and light (screenshots in docs/screenshots).
- `swift build -c release` (clean): **0 warnings, 0 errors**.
- `scripts/test.sh`: **126 tests in 20 suites passed** (≈9 s), 3 consecutive full runs, plus a final run after the permission fix: 126/126.
- `FileGuard --self-test` (sandboxed): **pass**: bookmark, FSEvents, SQLite persistence, search follows rename, checkpoint.
- App launch: sandbox container `history.sqlite` created at schema v1, WAL, auto_vacuum=incremental, 18 tables; files `-rw-------`.
- Benchmark (100,000 events): search by former name 3 ms, broad search 6 ms, offset 50k page 0.9 ms, insert ≈24k events/s, delta checkpoint 1.7 ms vs full 322 ms, 62 MB database. Details in docs/DATABASE.md.
