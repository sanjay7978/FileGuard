# ADR-0002: Identify files by (device, inode), never by name alone; label confidence

- Status: Accepted (Phase 0)
- Date: 2026-12-05

## Context
Names are not identity. The same name can exist in two folders, and renames change names. APFS inodes survive rename and move within a volume, but change on atomic save, clone, copy and cross-volume move. Hard links share an inode. We did not observe inode reuse, but we haven't ruled it out.

## Decision
- The primary key for matching is `(st_dev, st_ino)`. Path continuity is used for atomic saves (`replaced` events).
- Confidence levels: `observed` (flag and state agree), `inferred-high` (unique identity match), `inferred-low` (ambiguous, or source/destination unknown), `unknown`.
- Removed items are held for a grace period (1 s in the PoC, tunable) before reporting, so move halves can pair up.
- "Removed" never implies "permanently deleted". The fate is described separately (unlinked / renamed out of scope / unknown).
- Phase 2 evaluates document IDs (`docID`) for identity across safe-saves.

## Consequences
Investigation results can cite evidence (event IDs + identity). Some answers will honestly be "unknown".
