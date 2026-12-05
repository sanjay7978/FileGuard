# ADR-0001: FSEvents + snapshot reconciliation as the monitoring core

- Status: Accepted (Phase 0)
- Date: 2026-12-05

## Context
We need to record create/modify/rename/move/delete in user-chosen folders, without privileges and at low CPU cost. Options:
1. **FSEvents.** Unprivileged, efficient, with history replay. But flags are coalesced, there is no process info, renames are unpaired, and events can be dropped.
2. **kqueue / DispatchSource vnode.** Needs one file descriptor per watched file, so it doesn't scale to large trees.
3. **Endpoint Security.** Precise and process-attributed, but needs a special Apple entitlement, a system extension, root and Full Disk Access.
4. **Periodic polling scans.** Simple but expensive, with poor timing.

## Decision
Use FSEvents (file events + extended data) as the change *trigger*. Derive the truth by reconciling a snapshot against the current `lstat` state, matching items by `(device, inode)`. Every conclusion carries a confidence label. Dropped events trigger a rescan and a recorded monitoring gap.

## Consequences
- The PoC passed 27/27 controlled scenarios and recovered from real drops (TECHNICAL_FEASIBILITY.md).
- Process attribution is impossible, so the UI must say "unknown".
- The snapshot must scale (SQLite-backed with a path index) and rescans must be efficient.
- Endpoint Security stays an optional future add-on (Phase 8 research), and the core never depends on it.
