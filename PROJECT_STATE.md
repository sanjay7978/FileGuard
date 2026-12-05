# PROJECT_STATE.md

_Last updated: 2026-12-05_

## Current phase
**Phase 4 — Native user interface: COMPLETE, awaiting the user's review and explicit approval.**
Do NOT start Phase 5 until the user approves. Phases 0–4 are pushed (Phase 4 on 2026-12-06).

### Phase 4 summary
- Main window: `NavigationSplitView` with sidebar (Dashboard, Activity, Find a File, Folders; "Coming Later": Incidents P6, Recovery P7, Developer Sessions P8 as labelled placeholders), toolbar (pause/resume, add folder, details), banners (demo, startup error, unavailable folder with "Choose Again…"), file-details inspector.
- Screens: Dashboard (status hero + quick actions, stat tiles, Swift Charts 24h/7d activity, folders, recent changes, incidents placeholder, gaps); Activity (`Table`, search, type, folder, date and confidence filters, pagination, context menu, verified Reveal in Finder); Find a File (current and former names, removed files); File details (verified location, previous names, evidence timeline, completeness, recovery guidance); Folders (table, stop/restore access, ignored items, gaps); Onboarding; tabbed Settings; menu bar; keyboard commands.
- Core additions: `activityHistogram`, `summary`, `recordID(forEvent:)`, `gaps(folderID:overlapping:)`, confidence filter, `relinkFolder`, `DemoData`, demo mode on an in-memory database, onboarding flag, `--appearance` developer flag.
- Bugs found by running the real app and fixed: window content overflowing under the title bar (vertical `fixedSize` text in banners inflated the window's minimum size; found by measuring frames); live-inserted table and list rows overlapping (uniform heights); search header floating in the empty state; truncated columns; a test that indexed results after clearing them.

### Known limitations (Phase 4)
- No XCUITest and no Accessibility Inspector audit (needs Xcode). Accessibility labels, hints and keyboard paths exist and were partly exercised (Tab/arrow selection opens details), but a VoiceOver pass is still to do.
- Not visually captured: Settings window and Coming Later screens (macOS gave no image / clicks didn't reach the window while it was on another Space).
- Sidebar width isn't specially handled; window frame is remembered by AppKit.
- Demo mock emits events without file identities, so repeated demo cycles create several same-named records (demo only).
- Custom exclusions UI, notifications and launch at login remain for Phases 6 and 9 (labelled in Settings).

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
Phase 5 — File investigation engine (rename/move reconstruction across ambiguous cases, evidence citations, leaving-scope detection), building on the details inspector.

## Previous next step
Wait for approval of Phase 3. Then Phase 4 (native UI: onboarding, dashboard, activity, search, file details, folders, settings), built on the Phase 3 query APIs.

## Last verified build/test results (2026-12-05, MacBook Air M3, macOS 27.2.1, Swift 6.3.3, CLT only)
- **Phase 4:** clean release build **0 warnings**; `scripts/test.sh` **138 tests in 22 suites passed, 3 consecutive runs**; `--self-test` pass; real app checked in demo mode, dark and light (screenshots in docs/screenshots).
- `swift build -c release` (clean): **0 warnings, 0 errors**.
- `scripts/test.sh`: **126 tests in 20 suites passed** (≈9 s), 3 consecutive full runs, plus a final run after the permission fix: 126/126.
- `FileGuard --self-test` (sandboxed): **pass**: bookmark, FSEvents, SQLite persistence, search follows rename, checkpoint.
- App launch: sandbox container `history.sqlite` created at schema v1, WAL, auto_vacuum=incremental, 18 tables; files `-rw-------`.
- Benchmark (100,000 events): search by former name 3 ms, broad search 6 ms, offset 50k page 0.9 ms, insert ≈24k events/s, delta checkpoint 1.7 ms vs full 322 ms, 62 MB database. Details in docs/DATABASE.md.
