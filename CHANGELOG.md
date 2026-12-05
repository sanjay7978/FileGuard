# Changelog

All notable changes to this project are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org) once releases begin.

## [Unreleased]
### Added
- Phase 4: native SwiftUI interface: split-view main window with Dashboard (status, stats, Swift Charts activity, folders, recent changes, gaps), Activity table (search, type, folder, date and confidence filters, pagination, context menus), Find a File (current and former names), file-details inspector (verified location, previous names, evidence timeline, completeness, recovery guidance), Folders (restore access, stop monitoring, ignored items, gaps), onboarding, tabbed Settings (retention, size, stats, clear, integrity check, privacy), menu bar, keyboard commands. Clearly labelled Coming Later screens (Phases 6–8). Demo mode on a seeded in-memory database. `relinkFolder`, dashboard and details queries, `--appearance` developer flag. 138 tests.
- Phase 3: SQLite history (system library, no dependencies). Schema v1 with migrations; transactional event persistence with file records that follow identity across renames/moves; search by current or former filename (FTS5 trigram); event filters and pagination; per-file history; incremental checkpoints; persisted gaps, folders and pause state; retention by age and size; integrity check and damaged-file recovery; disk-full retry buffer; clear history with VACUUM. Dashboard search, history size settings. 126 tests, 100k-event benchmark.
- Phase 2: FSEvents monitoring engine. Per-folder actor with bounded ingestion and overflow recovery, indexed snapshots, normalizer with identity correlation and confidence labels, monitoring gaps, per-stream checkpoints with volume-database validation and verification rescans, pause/resume, unavailable-folder retry, exclusion rules, safe shutdown. Folder add/remove UI, gaps in the dashboard, read-only user-selected and bookmark entitlements, `--self-test`. 99 tests.
- Phase 1: native SwiftUI app shell (window, menu bar item, settings), `FileGuardCore` module (domain models, typed errors, OSLog logging, configuration, settings, folder-access bookmarks, monitoring and history service boundaries, demo/mock services), Swift Testing unit and integration targets, build/test/run/workspace scripts, sandboxed ad-hoc signed `.app` bundling.
- Phase 0: research, feasibility and architecture docs; ADRs 0001–0005; FSEvents proof of concept (`poc/fsevents-poc`).

### Fixed
- Main window content overflowed under the title bar (vertical `fixedSize` text inflated the minimum size); live-inserted table and list rows overlapped (now uniform heights).
- SQLite `-wal`/`-shm` files were created world-readable (0644); the database is now created 0600 before opening so they inherit owner-only permissions.
- Paths are canonicalized with realpath(3): `URL.resolvingSymlinksInPath()` stripped `/private`, so events were discarded as out of scope (found in Phase 2 integration tests).
