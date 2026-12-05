# ADR-0010: History data model: records follow identity, paths are history, persistence never runs ahead

- Status: Accepted (Phase 3)
- Date: 2026-12-05

## Decisions
1. **`file_records` = one file identity across its life.** `created` starts a record. `renamed`/`moved` move it: the record is found by identity *at the previous path*, falling back to that path. Folder renames move every present record beneath them with one indexed range update. `replaced` (atomic save) keeps the record of the *path* and adopts the new identity, and the temp file's record is marked `merged`. `removed` sets `status = removed`, never deletes anything.
2. **`record_paths` keeps every path a record ever had**, and the **FTS5 trigram `name_index`** keeps every distinct name. Searching "Assignment.pdf" therefore finds `College/DBMS_Assignment.pdf`. Names are NFC-normalized for search, so NFC/NFD spellings match.
3. **Events reference records** (`file_events.record_id`), so "what happened to this file" is a single indexed query.
4. **Persist first, then notify.** The engine writes to SQLite before broadcasting to the UI.
5. **A write failure is never silent.** Failed batches stay in a bounded retry buffer (100k events) and are retried on the next write. Checkpoints are refused until the buffer is flushed, so FSEvents replays rather than skips. On overflow, the count of lost events is recorded as a `storage-failure` gap.
6. **Snapshot persistence is incremental:** `SnapshotStore` keeps a change journal, so checkpoints write a delta in the same transaction as the event ID. A full save happens only the first time or after a failed save.
7. **Retention** (hourly, plus on demand) removes events older than N days (default 90), then the oldest events while the database exceeds the size cap (default 500 MB). It also deletes orphaned removed/merged records and old gaps. Present records, folders, checkpoints and snapshots are never deleted by retention. Space is returned with `incremental_vacuum`.
8. **Clear history** deletes events, records, names and gaps, then runs `VACUUM` so the data is physically removed, while keeping monitoring state.
9. **Integrity:** `PRAGMA quick_check` runs at every open. A damaged file is moved aside as `history-damaged-<time>.sqlite` (kept for the user) and replaced, and the UI is told. `integrity_check` plus `foreign_key_check` are available on demand. Files are owner-only (0600), including `-wal` and `-shm`.
10. **Removing a folder is a soft delete:** its history stays searchable.

## Consequences
- History and search survive restarts. Verified end to end: a file renamed while FileGuard was not running is still found by its original name after relaunch.
- The single-connection actor serializes reads behind writes. That's acceptable at the measured speeds and is a Phase 9 tuning point.
