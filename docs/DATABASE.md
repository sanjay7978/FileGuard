# Database (Phase 3)

SQLite 3.54 (system library, ADR-0009). File: `<data dir>/history.sqlite`. In the sandbox the data dir is `~/Library/Containers/io.github.sanjay7978.fileguard/Data/Library/Application Support/FileGuard/`. The file is owner-only (0600, including `-wal`/`-shm`), uses WAL journaling, `synchronous=NORMAL`, foreign keys ON and incremental auto-vacuum.

## Schema v1 (`FileGuard/Core/Database/Schema.swift`)
| Table | Purpose | Key indexes |
|---|---|---|
| `monitored_folders` | Folders the user chose (bookmark, soft-delete `removed_at`) | PK id |
| `file_records` | One row per file identity; `current_path`, `status` present/removed/merged | (folder_id, current_path); partial (folder_id, device, inode) WHERE present; (status, last_seen_at) |
| `record_paths` | Every path and name a record had | PK (record_id, path) |
| `name_index` | FTS5 trigram index over names, for substring search | FTS5 |
| `file_events` | Normalized events: kind, confidence, paths, names, identity, observed_at, source FSEvents IDs, raw flags, size, mtime, notes (JSON), origin, session | observed_at; (folder_id, observed_at); (record_id, observed_at); (folder_id, path) |
| `monitoring_checkpoints` | Per-stream resume point: root, FSEvents DB UUID, last event ID, pending removals | PK folder_id |
| `snapshot_entries` | The monitor's snapshot, saved incrementally | PK (folder_id, path) |
| `monitoring_gaps` | Gaps (upserted by id) | detected_at |
| `incidents`, `recovery_records`, `developer_sessions` | Created now for Phases 6–8 | — |
| `settings` | Engine settings (e.g. `monitoring.paused`) | PK key |
| `schema_migrations` | Migration log | PK version |

Times are REAL seconds since 1970 (UTC). Paths are relative to the monitored folder, except in `snapshot_entries`, where they are absolute. NULL means *genuinely unknown*: FileGuard never invents a responsible app or an operation time. `observed_at` is when FileGuard saw a change, not when it happened.

## Schema v3 (Phase 7)
| Table | Purpose |
|---|---|
| `version_objects` | One row per stored content (`sha256` PK, size, stored_at), WITHOUT ROWID |
| `file_versions` | One row per captured version: folder, record (SET NULL), path, name, sha256 → object, size, mtime, captured_at, event_uuid; indexes on record, (folder, path), captured_at, sha256 |
| `recovery_records` | + `sha256`, `verified` columns |

Versioning settings are stored under the `settings` key `versioning.settings` (JSON). The quota counts distinct objects (deduplicated bytes).

## Schema v4 (Phase 8)
| Table | Purpose |
|---|---|
| `developer_sessions` | (v1 placeholder, never written before) + `git_enabled`, `git_baseline` (JSON), `git_final` (JSON), `note`; index on `started_at`. `ended_at IS NULL` = running |
| `developer_session_folders` | session → folder (CASCADE), WITHOUT ROWID |

Sessions are time windows: reports query `file_events` by folder and `observed_at`. `file_events.session_id` stays unused. Placeholder counts read `snapshot_entries.file_flags & SF_DATALESS`.

## Phase 9 changes (no schema change)
- `PRAGMA secure_delete = FAST`. Clear History runs `VACUUM` plus `wal_checkpoint(TRUNCATE)` and now also clears developer sessions; `clearHistoryLeavesNoPathsInTheDatabaseFiles` scans the files for a cleared name.
- `append`:
  - an event with the same (folder, path, kind, source_event_ids) as a stored one is skipped (crash replay);
  - a non-storage failure writes events one by one, and only the failing ones stay buffered;
  - storage failures keep the whole batch for retry, and the engine retries every 5 s.
- `transaction`: a failed COMMIT rolls back and leaves the connection usable (it used to break every later write).
- `applyRetention(maxChunks:)` returns `complete == false` when more remains; the engine calls it in slices.

## Migrations
`Migrator` applies versions above `PRAGMA user_version` in order, each in its own transaction, logging to `schema_migrations`. It refuses a database newer than the app. Tested: a synthetic v2 (`ALTER TABLE … ADD COLUMN` + backfill) preserves v1 data, and an older migrator refuses the v2 file without modifying it. The Phase 2 `folders.json` is imported once (renamed `.imported`). Phase 2 checkpoint files are discarded, so those folders re-baseline; history was in memory in Phase 2, so there was nothing to migrate.

## Benchmarks
**Setup:** MacBook Air M3, macOS 27.2.1, release-mode tests on an APFS SSD. Synthetic dataset: 20,000 files × 5 events (create, modify, rename, move, modify) = **100,000 events**, inserted in transactions of 1,000. Each query timing is the median of 15 runs. Source: `DatabaseBenchmarks.hundredThousandEvents`.

| Operation | Result |
|---|---|
| Insert 100,000 events (with record maintenance) | 4.2 s ≈ 24,000 events/s |
| Search by **former** name (`invoice_1234`, trigram) | 3.0 ms |
| Search `report` (2,000 matching files, page of 50) | 5.9 ms |
| Search 2-character `ph` (scan path) | 5.0 ms |
| Recent events, page 1 / at offset 50,000 | 0.26 ms / 0.86 ms |
| Filter `.pdf` + kind = moved | 0.70 ms |
| Events in a 1-hour range | 1.3 ms |
| One file's full history | 3.0 ms |
| Checkpoint: full 100,000 snapshot entries / 100-entry delta / load | 322 ms / 1.7 ms / 196 ms |
| Retention: delete 50,000 old events | 0.36 s |
| Database size: 100k events + 100k snapshot entries | 62 MB (45 MB after retention) |

The spec target ("sub-second common search queries against 100,000 synthetic events") is met by more than 100×. These are indicative numbers, not formal Phase 9 benchmarks.

## Operations
- **Retention:** 30 s after launch, then hourly. Policy comes from Settings (keep N days, default 90; max size, default 500 MB).
- **Maintenance:** `PRAGMA optimize`, `incremental_vacuum`, `wal_checkpoint(TRUNCATE)` (after retention and at shutdown).
- **Inspect a copy:** `sqlite3 history.sqlite '.tables'` (quit FileGuard first, or open read-only).
