# PROJECT_STATE.md

_Last updated: 2026-12-06_

## Current phase
**Phase 7 — Safe recovery and optional versioning: COMPLETE, awaiting the user's review and explicit approval.**
Do NOT start Phase 8 until the user approves. Phases 0–6 are pushed; Phase 7 and the beta preparation are NOT committed yet.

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
- Incidents, recovery and developer-session tables exist but are unused until Phases 6–8.
- Still not tested: external/network/iCloud volumes, sleep/wake, real-app saves (from Phase 2).
- Full Xcode still not installed (needed before Phase 4 UI tests, app icon, archives).

## Open questions for the user
- Which products did "Chronos" and "Retrace" refer to?
- Install Xcode before Phase 4.
- License choice (before any release).

## Next exact step (after approval)
Commit and push Phase 7 (after approval). Then: external beta round 1 (owner recruits testers), and/or Phase 8 — Developer sessions and cloud diagnostics.

## Previous next step
Wait for approval of Phase 3. Then Phase 4 (native UI: onboarding, dashboard, activity, search, file details, folders, settings), built on the Phase 3 query APIs.

## Last verified build/test results (MacBook Air M3, macOS 27.2.1, Swift 6.3.3, CLT only)
- **Phase 7 (2026-12-06):** release build 0 warnings; `scripts/test.sh` **203 tests in 33 suites passed, 3 consecutive runs**; signed sandboxed bundle with user-selected read-write; `--self-test` pass.
- **Phase 6 (2026-12-06):** release build 0 warnings; `scripts/test.sh` **187 tests in 30 suites passed, 3 consecutive runs**; `--self-test` pass.
- **Phase 5 (2026-12-06):** `swift build` 0 warnings; `scripts/test.sh` **160 tests in 24 suites passed**.
- **Phase 4:** clean release build **0 warnings**; `scripts/test.sh` **138 tests in 22 suites passed, 3 consecutive runs**; `--self-test` pass; real app checked in demo mode, dark and light (screenshots in docs/screenshots).
- `swift build -c release` (clean): **0 warnings, 0 errors**.
- `scripts/test.sh`: **126 tests in 20 suites passed** (≈9 s), 3 consecutive full runs, plus a final run after the permission fix: 126/126.
- `FileGuard --self-test` (sandboxed): **pass**: bookmark, FSEvents, SQLite persistence, search follows rename, checkpoint.
- App launch: sandbox container `history.sqlite` created at schema v1, WAL, auto_vacuum=incremental, 18 tables; files `-rw-------`.
- Benchmark (100,000 events): search by former name 3 ms, broad search 6 ms, offset 50k page 0.9 ms, insert ≈24k events/s, delta checkpoint 1.7 ms vs full 322 ms, 62 MB database. Details in docs/DATABASE.md.
