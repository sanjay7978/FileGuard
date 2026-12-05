# ADR-0007: Monitoring engine design — bounded ingestion, per-stream checkpoints, verification

- Status: Accepted (Phase 2)
- Date: 2026-12-05

## Context
Phase 0 showed that FSEvents drops events in bursts, coalesces flags, and offers history replay that depends on a per-volume event database. Phase 2 must ingest asynchronously, survive bursts, checkpoint correctly, and handle the race between the initial scan and the stream start.

## Decision
1. **One `FSEventStream` per monitored folder (`FSEventStreamSource`).** The callback only copies the batch into an `AsyncStream` with `bufferingOldest(capacity)` (default 1,024 batches). A full buffer drops the batch, sets an overflow flag, and the consumer then does a full rescan and records a `queueOverflow` gap. Memory is bounded and nothing is silently lost.
2. **One actor per folder (`FolderMonitor`)** with a single consumer task. This gives strict ordering. State is mutated first and outputs are sent after.
3. **Normalization is a pure value type (`EventNormalizer`)** over a `FileSystemProbe`, so it is deterministic and unit-tested against a fake filesystem.
4. **Per-stream checkpoints:** `(folderID, rootPath, FSEvents database UUID of the root's device, lastEventID, snapshot, pending removals)`, saved atomically together, owner-only, every 15 s when dirty, and on pause and stop. A checkpoint is used only if the root path and the database UUID match. Event IDs are never compared across volumes.
5. **Startup race:** without a checkpoint, capture `FSEventsGetCurrentEventId()` *before* the baseline scan and start the stream from it. Changes made during the scan are replayed afterwards, and reconciliation is idempotent.
6. **Verification after history replay:** after `HistoryDone` following a checkpoint resume, rescan the folder. If the rescan finds differences that history did not contain, record a `historyIncomplete` gap.
7. **Root changes** (`RootChanged`, folder missing): the folder becomes *unavailable* (never "deleted") and is retried every 15 s.
8. **Paths are canonicalized with `realpath(3)`**, never `URL.resolvingSymlinksInPath()`, which strips `/private` and made every event look out of scope. This bug was found by the integration tests.
9. **The service persists before it notifies.** The engine appends to the `HistoryStore`, and the UI streams are lossy notifications.

## Consequences
- Bursts of 10,000 operations are fully accounted for in about 2 s, including genuine drop recovery.
- Phase 2 checkpoint files (about 4.4 MB per 20k items) were rewritten whole. **Superseded in Phase 3:** snapshot and checkpoint live in SQLite with incremental (delta) writes (ADR-0010).
- One stream per folder is simple. If many folders are monitored, a per-volume stream could cut overhead (revisit in Phase 9).
