# PROJECT_STATE.md

_Last updated: 2026-12-15_

## Current phase
**Phase 10 — Beta testing and public release: 0.1.0-beta.2 PUBLISHED as a GitHub pre-release (2026-12-15)** (latest; tag → `6f898fc`). Beta 1 was published the same day (tag → `1c35789`).
- Beta 2 release: https://github.com/sanjay7978/FileGuard/releases/tag/v0.1.0-beta.2. It contains the memory follow-up below; the downloaded assets pass `scripts/verify-release.sh`.
- Release: https://github.com/sanjay7978/FileGuard/releases/tag/v0.1.0-beta.1 (tag → `1c35789`; DMG, ZIP, SHA256SUMS, BUILD_INFO).
- The downloaded assets pass `scripts/verify-release.sh`. MIT licence. Private vulnerability reporting is on. CI is green (macOS 15.8, Swift 6.1.2).
- Not notarized: no Developer ID.
- Remaining, which only the owner can do: recruit 5–10 beta testers (docs/BETA_PLAN.md). Optional: Apple Developer Program for notarization; real-window screenshots of the new screens.
- No further phase is defined in the spec. Next work comes from beta feedback (P0/P1 triage in BETA_PLAN) and the follow-ups below.

### Post-release memory follow-up (2026-12-15, released in 0.1.0-beta.2)
- Compact snapshot (843 → 489 bytes per item), no whole-snapshot copy-on-write per event batch, rate-limited `malloc_zone_pressure_relief`. Results:
  - 100,000 files, window closed: 113 MB and 1.9 % CPU while editing (was 175 MB and 4.9 %);
  - 20,000 files: 74 MB and 1.8 %;
  - baseline scan 0.95 s (was 2.8 s).
- Still above 100 MB at 100,000 items, or with the main window open. See docs/PERFORMANCE.md. 244 tests.

### Phase 10 summary
- **Release candidate 0.1.0-beta.1** built and verified locally (build/dist: DMG, ZIP, SHA256SUMS, BUILD_INFO).
  - Ad-hoc signed with the hardened runtime and exact entitlements; **not notarized**: 0 signing identities on this Mac; needs the Apple Developer Program.
  - Rebuild after committing.
- **Reproducible release builds:** `ZERO_AR_DATE`, `-gnone`, `-oso_prefix`, `strip -S`. Byte-identical across clean builds and checkout folders.
  - Found and fixed: the debug map had leaked `/Users/<name>/…` into the release binary.
- **Scripts:** `scripts/release.sh`, `scripts/verify-release.sh`, `scripts/make-icon.swift` (app icon); `--capture-screenshots` (demo data).
- **Docs:** INSTALL.md (macOS 15+ "Open Anyway"), new README, RELEASE.md (versioning, signing/notarization requirements, un-run publish commands), release notes draft, RESUME.md, SECURITY.md (supported versions, scope, response targets), CHANGELOG release section, beta plan/report updates.
- **CI:** `.github/workflows/ci.yml` (build and test on macOS 15; no publishing). Not run yet, because it runs only after a push.
- **Fixes:** onboarding accuracy (versions read contents only if opted in), Folders card clipping, uneven report tiles.
- **Owner decisions (2026-12-12):** MIT licence; publishing approved; private vulnerability reporting turned on via the API; SECURITY.md response times kept.
- **CI fixes for Swift 6.1 and slow runners:** `SQLBindable` made `Sendable`; two test expressions split; an empty-array fix in `test.sh`; the real 1.0 s removal grace used on CI.

### Phase 9 summary
- **Audits:** two read-only code audits (security/privacy; concurrency/integrity/lifecycle). Every finding was verified against the code, then fixed or documented: docs/SECURITY_REVIEW.md. Threat model: docs/THREAT_MODEL.md.
- **Data-safety fixes:**
  - a failed COMMIT no longer breaks all later writes (high);
  - no checkpoint ahead of stored events;
  - crash replays are not stored twice and are not re-fed to incidents;
  - one bad event no longer blocks the rest;
  - storage retry timer while the disk is full;
  - stop/start race; double add/start;
  - Clear History really removes data (WAL truncate, secure_delete, sessions);
  - partial version copies swept;
  - `O_NOFOLLOW_ANY` for copies; `fchmod`; 0600 exports;
  - private error logs;
  - hardened Git binary and repository checks, and pipe deadlines.
- **Visibility fix:** FSEvents sends nothing when the folder's own volume is force-detached, so each folder root is now checked every 5 s and a disconnected drive shows as Unavailable.
- **Performance fixes:**
  - incident detection was quadratic, now linear (40,000 removals: 11.9 s → 0.43 s);
  - version capture runs off the actor with a bounded queue;
  - retention runs in slices;
  - UI updates are coalesced, and the Dashboard assigns only real changes (window-open editing CPU about halved);
  - notification prompts no longer stall the pipeline.
- **New features:**
  - user exclusions (Folders › Ignored items; folders re-baselined on change);
  - launch at login (SMAppService.mainApp, off by default, no helper);
  - an 8 s quit watchdog with concurrent folder stop;
  - `--benchmark` (in-sandbox, disposable data, sleep-guarded, runs marked invalid if the Mac sleeps);
  - `--self-test` no longer opens the real database.
- **Measurements:** docs/PERFORMANCE.md, raw data in docs/benchmarks/:
  - idle CPU 0.08 %;
  - menu-bar memory 74–85 MB at 20,000 files;
  - worst main-thread stall 58 ms;
  - search 3–6 ms at 100,000 events;
  - a burst of 30,000 file operations stored in 8.7 s with no gaps.

### Known limitations (Phase 9)
- **Memory target (< 100 MB) not met** with the main window open (about +50 MB) or for very large trees: the snapshot costs about 1.3 MB per 1,000 items (145–175 MB at 100,000 files). It holds up to roughly 50,000 items in the menu bar. Reducing the snapshot is the main performance follow-up.
- **Not exercised:**
  - real sleep/wake;
  - permission revocation in System Settings;
  - a real `kill -9` (crash simulated in-process);
  - soak runs longer than about 25 minutes.
- The SwiftUI `Window` scene did not present when the app was launched with benchmark arguments, so the benchmark hosts `MainWindow` itself. Normal launches are unaffected.
- Ordinary editing at 100,000 files costs 4.9 % CPU (window closed) for one change per second.

### Phase 8 summary (ADR-0015, ADR-0016)
- Core/Developer:
  - `DeveloperSessionService` (actor): one named session at a time over chosen folders; it survives restarts.
    - Stop waits 1.5 s for in-flight events, then records the end and the final Git snapshot.
    - Rename and delete; delete keeps the history.
  - `SessionReportBuilder` (pure): builds the report from stored events only.
    - Net per-file outcomes, following renames; files and folders counted separately; timeline.
    - Gaps and truncation disclosed; fixed "not attributed" statement.
  - `SessionReportExporter`: Markdown and JSON, saved where the user picks.
  - `GitInspector`: real Git only (Command Line Tools, Xcode or Homebrew; never `/usr/bin/git`); read-only status, config and rev-list.
    - Hardened: no optional locks, fsmonitor off, all filters neutralised.
    - Refuses to run on oddly named filters, and when cloud placeholders are present; timeout and output cap.
- Core/Cloud: `CloudDiagnostics` (location and vendor without the account name, per-file resource values, folder diagnosis, removal statements). Every statement is labelled fact / inference / unknown.
- Normalizer: `content-evicted` / `content-downloaded` events from `SF_DATALESS` flips. These are never removals and never feed incident rules.
- Schema v4: `developer_sessions` columns plus `developer_session_folders`.
- App:
  - Developer Sessions screen (list, start sheet, report, Git cards, export); menu-bar start/stop.
  - Folders › Storage & cloud card; inspector Cloud section.
  - No Coming Later screens remain.
- Research (ADR-0016): Endpoint Security process attribution needs a restricted Apple entitlement, a System Extension, Full Disk Access and Developer ID distribution. It is not implemented, and no entitlement was added.
- Sandboxed `--self-test` now checks Git inside the App Sandbox.

### Issues found and fixed during Phase 8
- A filter name containing "=" could make the `-c filter.<name>.clean=` override target the wrong key and leave the filter active → names are validated, and Git is not run otherwise (tested with a hostile repository).
- The start sheet's Git explanation was cut to one line and said "no Git installed" in demo mode → it is now a separate multi-line text with demo wording (found in the visual check).
- An old Phase 7 migration test hard-coded schema version 3 → it now uses the latest version.

### Known limitations (Phase 8)
- Not verified: whether the Git child process inherits security-scoped access to a folder chosen in the open panel. It works for the container. On failure the report shows Git's error as "Not available", never a guessed result.
- Files ignored only via the user's global Git ignore may show as untracked (the sandboxed home directory is the container).
- Real iCloud / File Provider eviction was not exercised. Provider upload state depends on what the provider reports to macOS.
- No process attribution (by design, ADR-0016).
- Visual check covered only the empty state and the start sheet; the report screen was checked by tests only.

### Phase 7 summary (ADR-0014)
- Core/Recovery:
  - `RecoveryEngine`: availability assessment with options and honest explanations; backup-folder search (ranked, no symlinks); `plan` (sanitized name, "(restored N)" on conflict); `restore`.
  - `restore` steps: exclusive temp copy while hashing → checksum compare → `renamex_np(RENAME_EXCL)`, retrying on a race → re-verify → record every outcome.
  - `VersionStore`: opt-in per folder; background capture queue; content-addressed, deduplicated 0600 objects.
  - Capture skips sensitive, dataless, oversized and changed-while-copying files.
  - Quota and retention enforcement deletes orphaned objects; delete all.
  - `FileHashing`: streamed SHA-256 and an exclusive, no-follow copy.
- Schema v3: `version_objects`, `file_versions`, and `recovery_records.sha256/verified`.
- App:
  - Recovery screen (removed files, recovery history, assessment, options, backup search, restore sheet).
  - Inspector "Recovery options…".
  - Settings › Versions (consent alert, limits, never-copy list, usage, delete all).
  - Privacy tab states when contents are kept.
  - Recovery moved out of Coming Later.
- Entitlement: user-selected read-write (restore destinations only).

### Beta preparation (done)
- Issue templates; `scripts/package-beta.sh`; docs/BETA_PLAN.md; docs/BETA_REPORT.md (internal round 0: all 10 guide tasks pass on the real engine, `BetaRoundZeroTests`).
- Finding P1 fixed: reviewing an incident resets its alert cooldown.
- A local zip `build/FileGuard-0.1.0-beta.1.zip` exists. It is unsigned and was not uploaded.
- External round 1 needs the owner to recruit testers; no external results exist.

### Issues found and fixed during Phase 7
- Path patterns like `Private/*` in the never-copy list were not honoured (folder prefixes only) → folder and glob path patterns are now supported, with a test.
- A Phase 6 migration test hard-coded schema version 2 → it now uses the latest version.
- A stray reload of versioning settings inside `dismiss` was removed.

### Known limitations (Phase 7)
- Versions contain content *after* observed changes only; coalesced saves are captured once; copies are plaintext in the user-only data folder (encryption at rest deferred to Phase 9).
- Trash and Time Machine are guided only; the Trash inference is low confidence.
- The new screens were not visually checked (computer control was unavailable); behaviour is covered by tests.
- Not tested: real Trash, Time Machine, external/network/iCloud volumes, very large files near the limit.

### Phase 6 summary (pushed)

- Core/Incidents:
  - `IncidentDetector`: sliding windows over distinct files, grouping (2 min), severity, evidence-only wording
  - rules: bulk removal 50/30 s, bulk modification 200/60 s, mass rename 50/60 s, important locations 1/5 min, unusual activity vs a 7-day baseline (≥10× and ≥300 events, ≥24 h history), lost access / disappeared folder (from gaps)
  - `IncidentService`: persist with `incident_events`, policy, review/dismiss/reopen, ignore-location exclusions, baselines
  - `NotificationPolicy`: open once, escalate once, 10-min cooldown per folder+rule, 6/hour cap
  - `DetectionSettings`: stored in the DB
- Schema v2: replaces the never-written v1 `incidents` placeholder; adds `incident_events`. Clear History and retention include incidents.
- App:
  - Incidents screen (status filter, explanation, evidence list → investigate, next steps, Reviewed / Dismiss… / Reopen / Show in Activity)
  - sidebar badge; dashboard Incidents card and tile; menu-bar indicator and shield icon
  - Settings › Alerts (all thresholds, cooldown, cap, important locations, exclusions, permission)
  - `UserNotificationNotifier` (permission requested only when needed); tapping an alert opens the incident
- MVP integration review: docs/MVP_REVIEW.md (verdict: ready for a small closed beta from source; public release blocked by signing/notarization, license, Xcode UI/a11y testing, real user validation, Phase 9 hardening).
- Beta tester guide: docs/BETA_TESTING.md.

### Issues found and fixed during Phase 6
- Demo incident evidence contradicted its description (creations vs removals) — demo seed fixed.
- MVP smoke test raced the async status stream — test now waits.
- "Mark as Reviewed" truncated in narrow layouts — shortened to "Reviewed" (help text explains).

### Known limitations (Phase 6)
- Thresholds are first guesses; beta feedback should tune them.
- Unusual-activity baselines refresh every 15 min and need ≥24 h of history.
- Incidents opened from rescans after a gap may bunch changes in time.
- The notification banner itself was not visually verified (macOS permission UI); delivery is unit-tested via `RecordingNotifier` and the policy.
- Still not tested: external/network/iCloud volumes, sleep/wake.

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
- Still not tested: external/network/iCloud volumes, sleep/wake, real-app saves (from Phase 2).
- Full Xcode still not installed (needed before Phase 4 UI tests, app icon, archives).

## Open questions for the user
- Which products did "Chronos" and "Retrace" refer to?
- Install Xcode before Phase 4.
- License choice (before any release).

## Next exact step
Owner: recruit beta testers and share the release link. Then triage feedback (BETA_PLAN), fix P0/P1, and cut `0.1.0-beta.3` with `scripts/release.sh beta.3` (bump `CFBundleVersion` to 3). Publishing it needs the owner's approval. Candidate follow-ups: notarization once a Developer ID exists; further memory work (window-open footprint, burst peaks).

## Previous next step
Wait for approval of Phase 3. Then Phase 4 (native UI: onboarding, dashboard, activity, search, file details, folders, settings), built on the Phase 3 query APIs.

## Last verified build/test results (MacBook Air M3, macOS 27.2.1, Swift 6.3.3, CLT only)
- **Phase 10 (2026-12-08):** `scripts/test.sh` **242 tests in 39 suites passed**; `scripts/release.sh beta.1` passed with all verifiable release checks (Gatekeeper "rejected" as expected: not notarized); reproducible binary `1a09f150…c1ed8` from two different checkout folders.
- **Phase 9 (2026-12-07):** release build 0 warnings; `scripts/test.sh` **242 tests in 39 suites passed, 4 consecutive runs** (after fixing a test race found by repeated runs); `--self-test` pass (including Git); entitlements unchanged; in-sandbox benchmarks at 2,000 / 20,000 / 100,000 files (docs/PERFORMANCE.md).
- **Phase 8 (2026-12-06):** release build 0 warnings; `scripts/test.sh` **224 tests in 36 suites passed, 3 consecutive runs**; `--self-test` pass, including Git in the sandbox; entitlements unchanged (sandbox, user-selected read-write, app-scope bookmarks).
- **Phase 7 (2026-12-06):** release build 0 warnings; `scripts/test.sh` **203 tests in 33 suites passed, 3 consecutive runs**; signed sandboxed bundle with user-selected read-write; `--self-test` pass.
- **Phase 6 (2026-12-06):** release build 0 warnings; `scripts/test.sh` **187 tests in 30 suites passed, 3 consecutive runs**; `--self-test` pass.
- **Phase 5 (2026-12-06):** `swift build` 0 warnings; `scripts/test.sh` **160 tests in 24 suites passed**.
- **Phase 4:** clean release build **0 warnings**; `scripts/test.sh` **138 tests in 22 suites passed, 3 consecutive runs**; `--self-test` pass; real app checked in demo mode, dark and light (screenshots in docs/screenshots).
- `swift build -c release` (clean): **0 warnings, 0 errors**.
- `scripts/test.sh`: **126 tests in 20 suites passed** (≈9 s), 3 consecutive full runs, plus a final run after the permission fix: 126/126.
- `FileGuard --self-test` (sandboxed): **pass**: bookmark, FSEvents, SQLite persistence, search follows rename, checkpoint.
- App launch: sandbox container `history.sqlite` created at schema v1, WAL, auto_vacuum=incremental, 18 tables; files `-rw-------`.
- Benchmark (100,000 events): search by former name 3 ms, broad search 6 ms, offset 50k page 0.9 ms, insert ≈24k events/s, delta checkpoint 1.7 ms vs full 322 ms, 62 MB database. Details in docs/DATABASE.md.
