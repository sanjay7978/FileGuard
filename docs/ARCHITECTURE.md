# Architecture

> Target architecture informed by the Phase 0 PoC; **Phase 1 implementation status** is in the section at the end.

## Overview
A single native macOS app (SwiftUI + AppKit where needed), sandboxed, with no helper daemons.

```
 FSEvents (fseventsd)                          User-selected folders (security-scoped bookmarks)
        │ batches (path, flags, eventID, inode)                     │
        ▼                                                           ▼
 FileMonitoringEngine ──► bounded ingest queue ──► EventNormalizationEngine ◄── SnapshotEngine (scan / rescan)
   (1 stream per volume,     (backpressure;           (reconcile old vs new state,   │
    checkpoint per UUID)      overflow ⇒ gap)          FileIdentityEngine matching)   │
                                                             │ normalized events + gaps
                                                             ▼
                                                     DatabaseLayer (SQLite/GRDB, WAL, batched tx)
                                                             │
        ┌──────────────┬──────────────┬───────────────┬──────┴─────────┬───────────────┐
   HistoryEngine  SearchEngine  IncidentDetection  InvestigationEngine  RecoveryEngine  DeveloperSession
        └──────────────┴──────────────┴──────┬────────┴────────────────┴───────────────┘
                                             ▼
                          NativeUserInterface (window + menu bar), NotificationManager
```
Cross-cutting: PermissionManager, SettingsManager, DiagnosticsManager (OSLog, privacy-redacted).

## Component responsibilities
| Module | Responsibility | PoC equivalent |
|---|---|---|
| FileMonitoringEngine | Own FSEvent streams, keep the callback cheap, track checkpoints per volume UUID | `EventStream`, `Watcher` |
| SnapshotEngine | Baseline scan and subtree rescans (lstat only, no symlink following) | `Snapshot` |
| FileIdentityEngine | `(dev, inode)` matching, hard-link and reuse ambiguity, docID (later) | inside `Normalizer` |
| EventNormalizationEngine | Reconcile batches into normalized events with confidence; pending-removal grace | `Normalizer` |
| DatabaseLayer | Schema, migrations, batched writes, retention | — (in-memory in PoC) |
| Others | As named in MASTER_SPEC §6 | — |

## Data flow rules
1. The FSEvents callback only copies the batch into a bounded queue. When the queue is full, record a gap and schedule a rescan; never block the callback.
2. Normalization is **state-based and idempotent**: reprocessing a path is harmless. This closes the startup race: capture the event ID → scan → start the stream `sinceWhen` that ID.
3. Snapshot state and events are committed in the same transaction as the checkpoint, so a crash can't leave the checkpoint ahead of the data.
4. Nothing is ever written inside monitored folders. The database lives in the app container.

## Concurrency model (planned)
- An `actor` per volume monitor owns the stream state. Normalization runs off the main actor.
- A single database writer (GRDB `DatabaseQueue`/`DatabasePool` writer), with readers for UI queries.
- The UI observes database changes. No file I/O on `@MainActor`.

## Database design (sketch, Phase 3)
Tables from the spec: `monitored_folders`, `file_records` (identity + current/last path), `file_events` (kind, confidence, prev/cur path, raw flags, source event IDs, observed_at, session), `monitoring_checkpoints` (folder, volume UUID, last event ID), `monitoring_gaps`, `incidents`, `recovery_records`, `developer_sessions`, `settings`. Indexes on path, name, and (dev, inode, observed_at).

## Error handling
Typed errors per module. An inaccessible path becomes a visible gap, never a silent skip. Database write failure stops checkpoint advancement, so events are replayed rather than lost.

## Permission model
Sandboxed, with `user-selected.read-only` + app-scoped bookmarks. No Full Disk Access, no root, no Endpoint Security in the core. A revoked or stale bookmark appears in the UI as a permission issue. See RESEARCH.md §4 and ADR-0003.

## Phase 1 implementation (as built)

### Targets (ADR-0006)
| Target | Folders | Contains |
|---|---|---|
| `FileGuardCore` (library) | `FileGuard/Core`, `FileGuard/Services`, `FileGuard/Shared` | Domain models, service protocols, implementations, mocks, logging, errors, configuration. No SwiftUI. |
| `FileGuard` (app) | `FileGuard/App`, `FileGuard/Features` | `@main` app, `AppModel`, menu bar, dashboard, settings |
| `FileGuardTests` | `FileGuardTests` | Deterministic unit tests (Core + `AppModel`) |
| `FileGuardIntegrationTests` | `FileGuardIntegrationTests` | Real filesystem in `mkdtemp` folders |

### Module map (what exists now)
| Spec module | Phase 1 type | Notes |
|---|---|---|
| Models | `DomainModels.swift`: `FileEvent`, `FileIdentity`, `Confidence`, `FileEventKind`, `MonitoredFolder`, `MonitoringStatus`, `DataOrigin` | Vocabulary matches the PoC |
| FileMonitoringEngine | `FileMonitoringService` protocol, `MonitoringEngine` (folders, bookmarks, status), `FolderMonitor` (per-folder actor), `FSEventStreamSource` (bounded ingestion) | Phase 2, ADR-0007 |
| SnapshotEngine | `SnapshotStore` (indexed by parent and identity), `SnapshotScanner`, `FileSystemProbe`/`LocalFileSystemProbe`, `ExclusionRules` | Phase 2 |
| EventNormalizationEngine + FileIdentityEngine | `EventNormalizer` (pure value type; identity correlation, pending removals, gaps), `RawFSEvent`/`FSEventFlags` | Phase 2 |
| Checkpoints | `FolderCheckpoint`, `CheckpointUpdate` (full/delta), `CheckpointPersistence` (implemented by `FileGuardDatabase`) | ADR-0007, ADR-0010 |
| DatabaseLayer | `FileGuardDatabase` actor (SQLite: events, records, search, checkpoints, gaps, folders, retention, integrity), `SQLiteConnection` wrapper, `Migrator`/`Schema`; `HistoryStore` protocol (+ `InMemoryHistoryStore` for demo/tests) | Phase 3, ADR-0009/0010, docs/DATABASE.md |
| IncidentDetectionEngine + NotificationManager | `IncidentDetector` (sliding windows, grouping, severity, wording), `IncidentService` (persist, policy, review), `NotificationPolicy`, `IncidentNotifier` (`UserNotificationNotifier` in app), `DetectionSettings` | Phase 6, ADR-0013 |
| InvestigationEngine | `InvestigationEngine` → `Investigation` (steps with evidence, path history, verified location verdict, findings, related candidates, summary); `InvestigationQueries` | Phase 5, ADR-0012 |
| HistoryEngine + SearchEngine (backend) | `searchFiles` (current + former names, FTS5 trigram), `events(matching:)`, `history(ofRecord:)`, `paths(ofRecord:)` | Phase 3; UI in Phase 4/5 |
| PermissionManager | `FolderAccessManager` (security-scoped bookmarks) | Entitlements added in Phase 2 |
| SettingsManager | `SettingsStore` (UserDefaults, injectable suite) | |
| DiagnosticsManager | `Log` (OSLog categories) | Paths are always `.private` |
| NativeUserInterface | `MainWindow` (split view + inspector), `DashboardView`, `ActivityView`, `SearchView`, `FileDetailView`, `FoldersView`, `ComingLaterView`, `OnboardingView`, tabbed `SettingsView`, `MenuBarContent`, `AppCommands`; per-screen view models | Phase 4, ADR-0011 |
| Diagnostics | `FileGuard --self-test` (in-sandbox FSEvents and bookmark check) | Phase 2 |
| Mocks | `MockMonitoringService` | Every event has `origin == .demo`, with a banner and DEMO badges in the UI |
| Composition root | `AppEnvironment.live / .demo / .make` | `--demo` launch argument selects demo services |

### Concurrency conventions (Swift 6 strict mode)
1. **Services are `actor`s** (or immutable `Sendable` structs). Shared mutable state lives only inside an actor.
2. **State flows out through `AsyncStream`s** created by `Broadcast<T>`: multi-subscriber, with a bounded per-subscriber buffer (`bufferingNewest`), so a slow consumer never blocks a producer or grows memory without limit. Status streams replay the latest value.
3. **UI state is `@MainActor @Observable`** (`AppModel`). It consumes streams in `Task`s and does no file I/O.
4. **No `DispatchQueue.main.sync`, no blocking waits** on the main actor. FSEvents (Phase 2) will deliver on its own serial queue and hand batches to an actor.
5. `@unchecked Sendable` only with a written justification (currently just `SettingsStore`, which wraps thread-safe `UserDefaults`).
6. Tests wait with bounded polling (`eventually`, ≤2 s), never fixed sleeps, except where the test asserts that something does *not* happen.

### Lifecycle
`FileGuardApp.init` → `compose()` (configuration → data directory with 0700 permissions → `AppEnvironment`) → `AppModel.start()` (subscribe, then `monitoring.start()`). The app keeps running in the menu bar when its window closes. If startup configuration fails, the app falls back to a temporary data directory and shows the error in a banner instead of crashing.

### Error handling
`FileGuardError` gives typed cases with a user-facing `errorDescription` and `recoverySuggestion`. Logs record the case, not private details (`privacy: .private`).

### Permissions in Phase 1
Entitlements: `app-sandbox`, `files.user-selected.read-only`, `files.bookmarks.app-scope` (Phase 2). No network, no write access to user files. The data directory resolves inside the sandbox container (`~/Library/Containers/io.github.sanjay7978.fileguard/…`).

## Phase 2 monitoring pipeline (as built)
```
FSEventStream (per folder, FileEvents + ExtendedData + WatchRoot)
   │ callback: copy batch → AsyncStream.bufferingOldest(1024)   ── full? → overflow flag
   ▼
FolderMonitor actor (single consumer, ordered)
   │ EventNormalizer.process(batch)  → events + gaps        (overflow → rescan + queueOverflow gap)
   │ HistoryDone after checkpoint resume → verification rescan (historyIncomplete gap if diffs)
   │ RootChanged / missing root → unavailable + retry every 15 s
   │ ticker 250 ms: finalize pending removals; checkpoint every 15 s if dirty
   ▼
MonitoringEngine actor → FileGuardDatabase.append (transaction: events + file records; retry buffer on failure)
   → Broadcast to UI (lossy notifications). Checkpoints: FolderMonitor → saveCheckpoint (delta, refused while writes pending)
```
Rules: see ADR-0007 (ingestion, checkpoints, startup race, realpath) and ADR-0008 (pause, folder contents). Accuracy limits: docs/MONITORING_ACCURACY.md.

## Phase 3 persistence (as built)
- One `FileGuardDatabase` actor owns one SQLite connection (WAL). All writes are transactional; reads are fast enough to share it (docs/DATABASE.md).
- The engine persists folders, the pause flag, gaps and checkpoints in the same database, plus events and records.
- `AppEnvironment.live` opens the database. A damaged file is recovered (UI banner). If the database can't be opened at all, it falls back to an in-memory database and warns that nothing will persist.

## Phase 4 user interface (as built)
```
FileGuardApp ── Window "main": MainWindow
   ├─ Sidebar: Dashboard · Activity · Find a File · Folders │ Coming Later: Incidents (P6) · Recovery (P7) · Developer (P8)
   ├─ Detail: BannerStack (demo / startup error / unavailable folders with "Choose Again…") + selected screen
   └─ Inspector: FileDetailView (verified location, previous names, timeline + evidence, completeness, recovery)
   ├─ MenuBarExtra: status, activity count, gaps, incidents (not yet), Find, Dashboard, Pause, Settings, Quit
   └─ Settings: General · History · Privacy · Advanced
AppModel (@MainActor): live status/folders/gaps/recent events from service streams; dataVersion → screens re-query (debounced)
Screen view models → FileGuardDatabase queries: summary, activityHistogram, events(matching:), searchFiles, record/paths/history, gaps(overlapping:)
```
Screenshots: docs/screenshots/. Design decisions and layout rules: ADR-0011.

## Phase 5 investigation (as built)
```
record ──► history(ofRecord) ─┐
            pathHistory ──────┼─► steps (own events + folder moves, cited) ─► locations
            folderMoves ──────┘
current path ─► probe.stat + identity compare (+ snapshot identity lookup) ─► LocationVerdict
records(withIdentity) / recordsMerged / records(sharingNames) / time-window candidates ─► RelatedFile candidates
gaps(overlapping lifetime) + event patterns ─► Findings  ─► evidence-only summary
```
Search: current/former name (FTS5 trigram), known path (any former path), extension, time window, folder, include removed.

## Phase 6 incidents (as built)
```
FolderMonitor → MonitoringEngine ─ append (persist) ─► IncidentService.process(events)
                                └─ gaps ─────────────► IncidentService.process(gap:)
IncidentService: IncidentDetector (windows → open/grow incidents) → upsertIncident + incident_events
              → NotificationPolicy (open once, escalate once, cooldown, hourly cap) → IncidentNotifier
              → Broadcast<IncidentUpdate> → AppModel → Incidents screen / dashboard / menu bar
User: Reviewed · Dismiss (+ ignore location → detection-only exclusion) · Reopen. No automatic actions.
```

## Phase 7 recovery and versioning (as built)
- `Core/Recovery` (ADR-0014):
  - `RecoveryModels`: availability, options, plans, results, `VersioningSettings`.
  - `FileHashing`: streamed SHA-256; exclusive, no-follow copy while hashing.
  - `VersionStore`: actor; opt-in capture queue, deduplication, quota and retention, integrity checks.
  - `RecoveryEngine`: assessment, backup-folder search, plan, restore that never overwrites.
- Data flow: `MonitoringEngine` → after persisting and incident processing → `VersionStore.enqueue` (non-blocking; only enabled folders).
- `AppEnvironment` creates the store: the data folder when live, a temporary folder in demo mode.
- `Database/VersionQueries`: versions, objects, policy enforcement (returns orphaned objects to delete from disk), recovery records, versioning settings. Schema v3.
- UI:
  - `Features/Recovery/RecoveryView`: removed files + recovery history, assessment with options, backup search, restore sheet (preview → destination → name/conflict → Restore → verified result).
  - Inspector link "Recovery options…".
  - Settings › Versions: per-folder consent alert, limits, never-copy list, usage, delete all.
- Entitlement: user-selected **read-write**, used only for restore destinations the user picks.

## Phase 8 developer sessions and cloud diagnostics (as built)
- `Core/Developer` (ADR-0015):
  - `DeveloperModels`: sessions, Git snapshots and comparisons, per-file changes, reports, fixed wording.
  - `GitInspector`: locates a real Git; hardened, read-only `status`/`config`/`rev-list`; porcelain v2 parser.
  - `SessionReportBuilder` (pure): net outcome per item, Git cross-reference, timeline, statements.
  - `SessionReportExporter`: Markdown and JSON.
  - `DeveloperSessionService` (actor): start/stop (settle delay, Git baseline and final snapshot), rename, delete, report.
- `Core/Cloud/CloudDiagnostics`: location classification, per-file status from resource values and lstat flags, folder diagnosis, removal statements. Metadata only.
- `EventNormalizer`: `contentEvicted` / `contentDownloaded` when `SF_DATALESS` flips with unchanged identity, size and mtime.
- `Database/SessionQueries`: sessions, the events window, placeholder counts from `snapshot_entries`, cloud events. Schema v4.
- `AppEnvironment.sessions` (the demo environment has no Git). `AppModel`: active session, start/stop/rename/delete, `cloudDiagnosis`.
- UI:
  - `Features/Developer/DeveloperSessionsView`: session list, start sheet, report (tiles, statements, chart, changed files, untracked list, Git cards, gaps, export).
  - Folders › Storage & cloud card; inspector Cloud section; menu-bar session items.
  - The sidebar has no Coming Later screens left.

## Phase 9 security, reliability and performance (as built)
- Audit results and fixes: docs/SECURITY_REVIEW.md. Threat model: docs/THREAT_MODEL.md. Measurements: docs/PERFORMANCE.md.
- **Database:**
  - `SQLiteConnection.transaction` survives a failed COMMIT;
  - `FileGuardDatabase.append` deduplicates replayed events by raw FSEvents IDs, isolates events that can't be written, and keeps them for retry;
  - retention runs in bounded slices (`maxChunks`);
  - `secure_delete=FAST`; Clear History truncates the WAL.
- **Monitoring:**
  - `FolderMonitor` never saves a checkpoint while emitted events are unpersisted (`emitsInFlight`), and `stopRequested` prevents stop/start races;
  - `MonitoringEngine` adds user exclusions (`setUserExclusions`, stored in `settings`, folders re-baselined), reserves paths during `addFolder`, stops folders concurrently, and runs a storage retry timer.
- **Incidents:** `IncidentDetector.TimeWindow` gives amortised O(1) windows with distinct-path counts; groups are mutated in place.
- **Versions:** `VersionStore` copies off the actor, has a bounded queue, enforces the quota by bytes, sweeps `.incoming-*`, and validates SHA object paths. `FileHashing` uses `O_NOFOLLOW_ANY` and `fchmod`.
- **Git:** `GitInspector` trusts only binaries owned by root or the user, requires a real `.git`, and reads pipes with handlers and deadlines.
- **Broadcast:** one lock for subscribe/replay and send/deliver.
- **App:**
  - `AppModel` coalesces UI updates (events every 0.5 s; folder counters every 1 s; state changes immediately). The Dashboard assigns only real changes.
  - Notifications are delivered off the pipeline.
  - Quit has an 8 s watchdog.
  - `LaunchAtLogin` (SMAppService.mainApp, opt-in).
  - The editable "Ignored items" card.
  - `--benchmark` (SandboxBenchmark) runs in the sandbox on disposable container data.
  - `--self-test` no longer opens the real database.
