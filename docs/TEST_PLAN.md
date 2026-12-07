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

## Phase 3 (executed)
`scripts/test.sh` → **126 tests in 20 suites, all passing; 3 consecutive full runs** (plus one owner-only file-permission assertion added afterwards and re-run).
- **FileGuardDatabase unit tests (21, in-memory SQLite):** schema and indexes; all-field round trip; idempotent append; rename/move chain = one record found by former name; folder rename relocates contents (prefix trap); removed stays searchable; folder removal; atomic save merges temp; move over existing; case/Unicode-insensitive search; short and wildcard queries; event filters and pagination; all-or-nothing batches; checkpoint refused while writes pending; retry-buffer overflow → storage-failure gap; checkpoint full/delta; gap upsert; folder soft delete and settings; retention by age keeps present files; clear history.
- **Database integration (6, on disk):** close/reopen keeps everything (and files are 0600); v2 migration preserves data and an older app refuses a newer DB; damaged file moved aside and replaced; simulated disk-full (`max_page_count`) buffered then flushed with no loss; **engine restart: a file renamed while not running is still found by its original name**; Phase 2 folder list imported once.
- **Benchmark (1):** 100,000 events (see docs/DATABASE.md); asserts sub-second queries.
- All Phase 2 monitoring tests now run against the real SQLite backend.

## Phase 4 (executed)
`scripts/test.sh` → **138 tests in 22 suites, all passing; 3 consecutive runs.** New:
- **Interface models (12):** histogram and summary queries; event → record lookup and confidence filter; Activity filter → query mapping (custom range swap, uncertain only); Activity pagination 200/400/450 with no duplicates, live reload keeps rows, kind filter; Search finds former names; File details (previous names, timeline, weakest confidence, "can't verify" when not monitored, verified absent/present on disk); Dashboard model; sidebar marks unbuilt screens with phases; demo data always labelled; onboarding on first live run, Find and Inspect navigation; demo mode never shows onboarding.
- **Engine relink (1, real FSEvents):** a folder that became unavailable is re-granted and monitoring resumes with the same folder ID.
- **Manual visual verification (real app, demo mode, via screenshots):** dashboard (dark and light), Activity table (live inserts keep uniform rows), Find a File (former names, removed files), file-details inspector (opened by keyboard: Tab + ↓), Folders. Found and fixed: window content overflowing under the title bar; overlapping live-inserted rows; floating search header in the empty state; truncated columns. Not captured: the Settings window (macOS returned no image while it was on another Space) and the Coming Later screens (sidebar clicks didn't reach the off-Space window; covered by view logic and a test).
- **Not possible without Xcode:** XCUITest UI automation, VoiceOver audit with Accessibility Inspector.

## Phase 5 (executed)
`scripts/test.sh` → **160 tests in 24 suites, all passing.**
- **InvestigationEngine (18, in-memory DB + fake filesystem):**
  - spec example reconstructed and verified, with every step citing evidence
  - identical names never merged
  - atomic replacement followed by path, with the temp file linked
  - directory rename explained by the cited folder event
  - a path change without evidence is not invented
  - reused identifier flagged
  - a file leaving and returning is "probably the same", kept separate
  - hard links ambiguous
  - leaving the folder never called deletion; unlinked → "not proof"
  - moves between monitored folders linked by identity; moves across volumes only a low-confidence possible match
  - all location outcomes (different item, found elsewhere, not there, unverified)
  - history starting mid-life; unknown origin; copies
  - gaps scoped to the file's folder; demo files never verified
  - search by known former path, extension and time
- **Investigation integration (3, real FSEvents):**
  - spec scenario plus a parent-folder rename → 4 cited steps, verified on disk, found by the original name
  - real atomic save plus duplicate names
  - move out ("Trash-like") vs move to another monitored folder
- **Interface (+2):** investigation model verification on disk; combined search criteria.
- Benchmarks re-run under heavy unrelated system load (load average ≈9, ffmpeg ≈360% CPU): all queries still sub-second (search by former name 10–11 ms). The Phase 3 numbers on an idle machine remain the reference.

## Phase 6 (executed)
`scripts/test.sh` → **187 tests in 30 suites, all passing; 3 consecutive runs.**
- **Normal workloads stay quiet (7):** developer editing session; 800-photo import; small cleanup, git checkout and note renames below thresholds; removals spread out; excluded locations (node_modules, .git); demo events; disabled rule.
- **Unusual workloads (10):**
  - the spec example (50 in 30 s → one incident with 50 evidence events and an explained threshold); 49 → none
  - 2,000 removals → one grouped high incident, escalation, 2,000 evidence events
  - separate bursts → separate incidents
  - mass modification explained without accusations (forbidden words checked)
  - mixed rules
  - an important location alerts on a single removal
  - custom thresholds
  - unusual activity needs a baseline, history and a minimum
  - lost access / disappeared folder, with no duplicate notes
- **NotificationPolicy (3):** once, then cooldown, then again; escalation once; demo, disabled and hourly cap.
- **IncidentService (4):** a burst across many batches gives one stored incident and ≤2 alerts; review, dismiss, reopen and ignore-location persist and suppress repeats; settings persist; Clear History removes incidents; common-location suggestion.
- **Integration (3):** schema v1→v2 migration preserves history; real FSEvents normal vs 120-file deletion (one incident, one alert, 120 evidence events); **MVP smoke test** (full user journey through AppModel, including restart).
- **Manual:** Incidents screen in demo (list, explanation, evidence, next steps, actions); demo evidence consistency fixed.

## Phase 7 (executed)
- Unit (`RecoveryTests`):
  - name sanitizing (no traversal, no control characters, length);
  - unique "(restored N)" names, case-insensitive conflicts;
  - versioning off by default; sensitive defaults and custom folder/glob patterns;
  - settings round trip; only versions and backup files can be restored.
- Integration (`RecoveryIntegrationTests`, real FSEvents, disposable temp folders only):
  - v2→v3 migration keeps history and incidents;
  - capture, dedup and 0600 objects, with sources untouched;
  - nothing copied when the folder is not enabled;
  - sensitive and oversized files skipped; a file changing during the copy is skipped with no temp leftovers; unchanged content is not stored again;
  - quota removes the oldest copies from disk; delete-all leaves user files alone;
  - deleted file → assessment → restore next to an existing same-name file → saved as "(restored)", existing file intact, verified, recorded;
  - a file appearing at the target during restore is not replaced;
  - a corrupted stored copy fails the checksum and writes nothing; a read-only destination fails; both are recorded;
  - a moved-out file offers the Trash (low confidence); the backup search ranks the same-path copy first and ignores symlinks; restore from the backup leaves the backup untouched.
- Not done: visual check of the new screens (computer control was unavailable at the end of the phase). Real Trash, Time Machine, external drives and iCloud were not exercised.

## Phase 10 (executed)
- `scripts/release.sh beta.1`: full suite (242 tests) → bundle → in-sandbox self-test → ZIP + DMG → `verify-release.sh`.
  - All verifiable checks pass: checksums, identical binaries in ZIP and DMG, strict signature, hardened runtime, exact entitlements, icon, arm64, no local build paths, no networking APIs, self-test of the packaged copy.
  - Gatekeeper rejects the quarantined copy, as expected for an un-notarized build.
- **Reproducible builds:** two clean builds in the project folder, and a build from a fresh copy in another folder, gave byte-identical binaries.
  - This found that the debug map leaked `/Users/<name>/…` paths, which `strings` didn't show; it is now fixed and checked.
- **Build from source** from a clean copy (no caches): builds, self-test passes.
- **Screenshots:** captured in demo mode (`--capture-screenshots`). This found two layout issues, now fixed: clipped Folders cards and uneven report tiles.
- **Not done (needs a person):**
  - first-launch "Open Anyway" on a quarantined download;
  - installing into /Applications on a tester's Mac;
  - external beta round 1;
  - CI on GitHub (runs only after a push).

## Phase 9 (executed)
- Unit (`ReliabilityUnitTests`, `DatabaseTests`):
  - user exclusion parsing (rejects "*", ".", ".."; 200-rule cap; editor round trip);
  - 50,000-event incident burst well under 5 s, with linear scaling measured;
  - sliding window trim and distinct counts;
  - Broadcast never leaves a subscriber on an older value (stress, 50 rounds);
  - retention in bounded slices;
  - version object paths can't escape;
  - a failed COMMIT doesn't break later transactions;
  - a failing event doesn't hold back its batch and is retried;
  - replayed events are not stored twice and create no phantom record.
- Integration (`ReliabilityIntegrationTests`, `DatabaseFailureTests`; real FSEvents, temp folders, small `hdiutil` disk images, no sudo):
  - user exclusions apply, persist across relaunch and can be removed;
  - four concurrent adds of one folder add it once;
  - removing a folder while it starts leaves no stream or checkpoint;
  - crash simulation (stale checkpoint, abandoned monitor, change made while down): nothing lost or duplicated;
  - **external drive force-detached** → Unavailable, gap and "Limited monitoring"; re-attached → resumes, gap closed, new changes recorded (this found that FSEvents sends nothing when the folder's own volume disappears, so a periodic root check was added);
  - **real disk full** (6 MB volume holding FileGuard's data, filled) → visible failure; after freeing space all 300 changes are stored by the retry timer without new activity;
  - SQLITE_FULL via `max_page_count` → all-or-nothing batch kept, saved later;
  - Clear History leaves no cleared name in `history.sqlite`, `-wal` or `-shm`;
  - a file reached through a symlinked folder is never copied;
  - partial version copies are swept.
- Existing suites updated deliberately (not weakened):
  - `aBatchIsAllOrNothing` became `aFailingEventDoesNotHoldBackItsBatch` (new design: good events saved, the failing one kept for retry);
  - beta round 0 task 7 checks the database instead of the 50-item live feed, which is now coalesced;
  - the crash test waits between create and rename so they are separate events.
- Benchmarks: docs/PERFORMANCE.md (in-sandbox `--benchmark`, full scale and 100,000 files; `DatabaseBenchmarks` at 100,000 events).
- `--self-test` passes (including Git); release build 0 warnings.
- Not done:
  - real sleep/wake (no automation without user interaction);
  - permission revocation in System Settings (simulated in earlier phases via unreadable folders and unresolvable bookmarks);
  - a real `kill -9` of the app process (crash simulated in-process);
  - long-run soak beyond about 25 minutes.
- **Intermittent failure, diagnosed and fixed (test race, not a product bug).** Beta round-0 sometimes found three incidents after relaunch. Diagnostics printed on failure showed:
  1. task 7 continued as soon as the incident reached 50 files and marked it reviewed;
  2. the last 12 desktop removals arrived about 50 ms later, after the review and after task 9 lowered the threshold to 10;
  3. so they correctly opened a new incident.

  Phase 9's faster pipeline changed the timing. The test now waits for all 62 removals (a stricter check). Four consecutive full runs pass.

## Phase 8 (executed)
- Unit (`DeveloperSessionTests`, `CloudDiagnosticsTests`, `AppModelTests`, `InterfaceModelTests`):
  - porcelain v2 parsing (spaces, renames with original path, conflicts, untracked, initial repository, entry cap);
  - every configured filter neutralised, oddly named filters refuse Git, `/usr/bin/git` never a candidate, object IDs validated;
  - net outcomes through renames, removal-then-recreate, temporary files, cloud-only and attribute-only changes; directories counted separately;
  - Git comparison: newly / pre-existing / no longer changed / not observed, untracked changed files, ignored files, files outside the repository;
  - pre-existing Git changes never reported as session changes; unavailable Git explained;
  - gaps and truncation disclosed; no attribution wording; Markdown escaping and JSON round trip;
  - database persistence, one session at a time, window bounds, delete keeps history;
  - cloud location classification (no account names), fact / inference / unknown statements, eviction and download events vs a real edit;
  - demo session over the demo folder without Git; sidebar has no Coming Later screens.
- Integration (`DeveloperSessionIntegrationTests`, real Git and FSEvents in temp folders):
  - hostile repository (content filter + fsmonitor hook + stale index): status correct, neither program runs, every `.git` file byte- and mtime-identical. A manual control run showed plain `git status` does run both;
  - oddly named filter → Git not run; broken repository reported; shallow repository discovery ignoring symlinks;
  - end-to-end session: modified, created/untracked, renamed, deleted, ignored, outside-repo and pre-existing files classified correctly; repository unchanged;
  - Git skipped when the snapshot shows cloud placeholders; v3 → v4 migration keeps data.
- Sandboxed app `--self-test`: Git status works inside the App Sandbox (Command Line Tools Git).
- Not done:
  - Git against a folder chosen through the open panel (security-scoped access inheritance by the Git child) was not verified;
  - real iCloud Drive / File Provider eviction was not exercised (needs a signed-in provider);
  - visual check covered only the Developer Sessions empty state and the start sheet (the window then sat on another Space, behind a full-screen app).

## Unit tests (Phase 7+, deterministic)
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
