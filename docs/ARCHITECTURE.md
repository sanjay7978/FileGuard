# Architecture (initial — from Phase 0)

> This is the target architecture, informed by the PoC. Details are refined in Phases 1–3 and recorded as ADRs.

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
