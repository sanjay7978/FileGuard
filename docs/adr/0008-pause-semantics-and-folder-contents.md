# ADR-0008: Pause semantics; events for contents of new folders

- Status: Accepted (Phase 2)
- Date: 2026-12-05

## 1. Pause means "do not record"
**Options:** (a) on resume, replay FSEvents history for the paused period; (b) on resume, re-baseline silently.
**Decision:** (b). Pausing is an explicit privacy/control action, so changes made while paused are not recorded individually. On resume the folder is rescanned, the snapshot replaced, and the `paused` gap gets an end time and the **count** of items that differed. That way the user knows something changed, without a record of what.
**Consequence:** History has a visible hole for the pause period, by design.

## 2. Every item inside a newly appeared folder gets its own event
**Context:** When a new folder's event arrives, scanning it may find files whose own events have not arrived yet, or will never arrive (a folder moved in from outside). The Phase 0 PoC folded these into a note on the folder event, so in a 5,000-file burst about 1,700 files had no individual record. This broke future search and history.
**Decision:** Emit one event per contained item: `created` (inferred-high, "found inside the new folder") or `moved-into-scope` (inferred-low). Their later duplicate FSEvents are no-ops because reconciliation is idempotent.
**Consequence:** Event volume equals item count, which matches what FSEvents itself would send for a copy. A folder *renamed* within scope still produces one event: its contents are not new, and their stored paths are updated through the snapshot.
