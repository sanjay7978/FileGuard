# Changelog

All notable changes to this project are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org) once releases begin.

## [Unreleased]

## [0.1.0-beta.2] — 2026-12-15 (GitHub pre-release, not notarized)
Build 2. Release: https://github.com/sanjay7978/FileGuard/releases/tag/v0.1.0-beta.2 (tag → `6f898fc`). Notes: docs/RELEASE_NOTES_0.1.0-beta.2.md.

### Changed (performance)
- **Lower memory and CPU for large folders.** At 100,000 files with the window closed: 113 MB and 1.9 % CPU while editing, down from 175 MB and 4.9 %. Baseline scan 0.95 s instead of 2.8 s. Changes:
  - compact snapshot layout (843 → 489 bytes per item);
  - no whole-snapshot copy-on-write per event batch;
  - free memory returned to the system after scans, bursts and full saves (`malloc_zone_pressure_relief`, rate-limited).

  Details: docs/PERFORMANCE.md.

## [0.1.0-beta.1] — 2026-12-15 (GitHub pre-release, not notarized)
First beta: Phases 0–10, the MIT licence and CI fixes. Not notarized (ad-hoc signed). Release: https://github.com/sanjay7978/FileGuard/releases/tag/v0.1.0-beta.1 (tag → `1c35789`). Notes: docs/RELEASE_NOTES_0.1.0-beta.1.md.

### Added
- MIT License (owner's choice); included in the DMG.
### Fixed
- Builds and tests with Swift 6.1 (CI's Xcode 16.4, macOS 15.8):
  - `SQLBindable` is now `Sendable`;
  - two test expressions were split so the older compiler can type-check them;
  - `scripts/test.sh` works with an empty flag array under bash 3.2;
  - timing-sensitive tests use the app's real 1.0 s removal grace on slow CI runners.

  CI is green.
### Added (Phase 10)
- Phase 10 (release preparation): app icon; clearer onboarding; installation guide (docs/INSTALL.md); professional README; reproducible release builds (`ZERO_AR_DATE`, byte-identical binaries verified); `scripts/release.sh` (ZIP + DMG + SHA256SUMS + BUILD_INFO) and `scripts/verify-release.sh`; release process with signing/notarization requirements (docs/RELEASE.md); CI workflow (build + test on macOS 15); security policy with scope and response times; screenshots tool (`--capture-screenshots`, demo data only); release readiness report.
### Fixed
- Folders: the three bottom cards stacked and clipped their text; they are now side by side in a scrolling area.
- Developer session report: uneven tile heights.
- Onboarding said FileGuard never reads file contents; it now explains that only opt-in versions do.

### Added (Phases 0–9)
- Phase 9: security, reliability and performance.
  - Two code audits, every finding verified then fixed: docs/SECURITY_REVIEW.md.
  - Threat model: docs/THREAT_MODEL.md. In-sandbox benchmark (`--benchmark`) with measurements against the targets: docs/PERFORMANCE.md.
  - New: user-configurable monitoring exclusions (Folders › Ignored items); optional launch at login (SMAppService, off by default); periodic folder-root check (a force-detached drive is now shown as unavailable); storage retry timer.
  - 242 tests.
### Fixed
- A failed COMMIT (for example on a full disk) broke every later database write until relaunch.
- Incident detection was quadratic during bursts (now linear; a burst of 30,000 file operations is stored in 8.7 s instead of 21 s).
- Checkpoints could get ahead of stored events (crash window).
- Replayed events after a crash were stored twice and could open duplicate incidents.
- Stop/start races leaked FSEvents streams.
- Double "Add Folder" or "Start Session".
- Version capture blocked the monitor; its queue was unbounded.
- The notification permission prompt could stall a folder.
- Long retention passes blocked writes.
- A Broadcast stale-value race.
- One bad event blocked all later writes.
- Git pipe hang.
- Clear History left data in the WAL, and kept developer sessions.
- Partial version copies survived Delete All.
- Symlinks in intermediate path components were followed when copying versions.
- Session exports were readable by other users (now 0600).
- Error text containing paths was logged publicly.
- Every live event re-rendered the main window (UI updates are now coalesced; Dashboard CPU while editing roughly halved).
- Phase 8: developer sessions and cloud diagnostics (ADR-0015, ADR-0016).
  - Developer Sessions screen (replaces the Coming Later placeholder): start/stop a named session over chosen folders; one at a time; it survives restarts; menu-bar start/stop.
  - Session report built only from stored events: net per-file outcome (created, modified, moved/renamed, removed, temporary, attributes, cloud state), counts, timeline chart, gaps and truncation disclosed, fixed "not attributed to any app or agent" statement. Export to Markdown or JSON.
  - Optional read-only Git comparison (start vs stop): no optional locks, fsmonitor and content filters disabled, real Git only (never `/usr/bin/git`), skipped when a repository contains cloud placeholders or an oddly named filter; untracked files changed during the session; changes that existed before the session are not reported as session changes.
  - Cloud diagnostics: storage location (iCloud Drive, File Provider vendor without the account name, network/external volume), placeholder counts from the snapshot, new `content-evicted` / `content-downloaded` events (local copy removed vs downloaded, never a removal), per-file cloud state in the inspector; every statement labelled Confirmed / Likely / Unknown.
  - Schema v4 (`developer_sessions` columns, `developer_session_folders`). The sandbox self-test now checks Git. Endpoint Security research (ADR-0016): not implemented, no new entitlement. 224 tests.
- Phase 7: safe recovery and opt-in versioning (ADR-0014).
  - Recovery screen: availability assessment (still exists / FileGuard copies / maybe in the Trash / backup copy / unknown / none), guided Trash and Time Machine, backup-folder search.
  - Restore preview with a chosen destination, conflict names "(restored N)", an exclusive rename that never overwrites, SHA-256 verification and recorded history.
  - Settings › Versions: per-folder consent, quota, retention, size limit, never-copy list, usage, delete all.
  - Schema v3. The user-selected entitlement is now read-write, for restore destinations only. 203 tests.
- Beta preparation: issue templates, `scripts/package-beta.sh`, beta plan and internal round-0 report (all 10 guide tasks pass).
### Fixed
- Reviewing an incident now resets its alert cooldown, so a new incident of the same kind alerts again (beta round 0, P1).
- Phase 6 (MVP): explainable rule-based incidents (bulk removal, bulk modification, mass rename, important locations, unusual activity vs the folder's baseline, lost access or disappeared folder); sliding windows, grouping, severity; notifications with cooldown, escalation-once and hourly cap; review, dismiss (optionally ignoring a location) and reopen; Incidents screen, dashboard and menu-bar indicators, Settings › Alerts; schema v2 (incidents, incident_events). MVP integration review and beta tester guide. 187 tests.
- Phase 5: evidence-based file investigation. Cited timeline including folder moves; path history; location verified by path and identity (or found elsewhere through the snapshot); honest verdicts for leaving, unlinking and unknown removal; findings for unknown origin or fate, gaps, uncertain steps, atomic saves, copies, hard links and reused identifiers; related-file candidates (another monitored folder, possible cross-volume match, returning file, same name, temporary save file), never merged. Search by known former path, extension and time. Investigation inspector UI. 160 tests.
- Phase 4: native SwiftUI interface: split-view main window with Dashboard (status, stats, Swift Charts activity, folders, recent changes, gaps), Activity table (search, type, folder, date and confidence filters, pagination, context menus), Find a File (current and former names), file-details inspector (verified location, previous names, evidence timeline, completeness, recovery guidance), Folders (restore access, stop monitoring, ignored items, gaps), onboarding, tabbed Settings (retention, size, stats, clear, integrity check, privacy), menu bar, keyboard commands. Clearly labelled Coming Later screens (Phases 6–8). Demo mode on a seeded in-memory database. `relinkFolder`, dashboard and details queries, `--appearance` developer flag. 138 tests.
- Phase 3: SQLite history (system library, no dependencies). Schema v1 with migrations; transactional event persistence with file records that follow identity across renames/moves; search by current or former filename (FTS5 trigram); event filters and pagination; per-file history; incremental checkpoints; persisted gaps, folders and pause state; retention by age and size; integrity check and damaged-file recovery; disk-full retry buffer; clear history with VACUUM. Dashboard search, history size settings. 126 tests, 100k-event benchmark.
- Phase 2: FSEvents monitoring engine. Per-folder actor with bounded ingestion and overflow recovery, indexed snapshots, normalizer with identity correlation and confidence labels, monitoring gaps, per-stream checkpoints with volume-database validation and verification rescans, pause/resume, unavailable-folder retry, exclusion rules, safe shutdown. Folder add/remove UI, gaps in the dashboard, read-only user-selected and bookmark entitlements, `--self-test`. 99 tests.
- Phase 1: native SwiftUI app shell (window, menu bar item, settings), `FileGuardCore` module (domain models, typed errors, OSLog logging, configuration, settings, folder-access bookmarks, monitoring and history service boundaries, demo/mock services), Swift Testing unit and integration targets, build/test/run/workspace scripts, sandboxed ad-hoc signed `.app` bundling.
- Phase 0: research, feasibility and architecture docs; ADRs 0001–0005; FSEvents proof of concept (`poc/fsevents-poc`).

### Fixed
- Main window content overflowed under the title bar (vertical `fixedSize` text inflated the minimum size); live-inserted table and list rows overlapped (now uniform heights).
- SQLite `-wal`/`-shm` files were created world-readable (0644); the database is now created 0600 before opening so they inherit owner-only permissions.
- Paths are canonicalized with realpath(3): `URL.resolvingSymlinksInPath()` stripped `/private`, so events were discarded as out of scope (found in Phase 2 integration tests).
