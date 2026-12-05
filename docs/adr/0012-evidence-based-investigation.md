# ADR-0012: Evidence-based file investigation; never fabricate history

- Status: Accepted (Phase 5)
- Date: 2026-12-06

## Context
Users ask "what happened to my file?". The answer must hold up even when evidence is partial: names collide, apps save by replacement, folders move without per-item events, files leave the monitored folder, identifiers get reused, and history is trimmed by retention. A confident-sounding but invented story is worse than an honest "unknown".

## Decision
`InvestigationEngine` (Core, stateless) produces an `Investigation` for one file record:

1. **Steps are only built from evidence.** Each step is either one of the file's own stored events, or a path change caused by a stored *folder* rename/move. The folder event is found by time (±2 s) and path prefix, and is cited. A known path with no surviving explanation produces a *finding* ("part of the history is no longer available"), never a step.
2. **Every step and finding carries `Evidence`:** FileGuard event IDs, raw macOS FSEvents IDs, and the reasoning (for example "same device and inode", or "checked on disk just now").
3. **Location is verified, not assumed.** For a present record in a folder that is monitored right now, FileGuard checks the path on disk *and* compares identity. The outcomes are: verified, different item at the path, found elsewhere (via the snapshot plus an on-disk identity check), not at the last known path, or unverified. Only verified paths can be revealed in Finder, and Finder re-checks just before opening.
4. **Removal is never called deletion.** The verdict distinguishes three cases: left the folder (rename out, often the Trash), unlinked ("not proof the data is gone"), and unknown.
5. **Related files are candidates, never merged.** Each is shown with a relation, a confidence and a reason:
   - **Continued in / came from another monitored folder:** same identity within 120 s. Inferred, high confidence.
   - **Possible match:** same name and size, different identity, within 120 s. Low confidence, labelled "not confirmed". Covers moves across volumes and copies.
   - **Probably the same file returning:** same identity, same folder, later, and it arrived by a move. Low confidence.
   - **Reused identifier:** same identity but created separately. Treated as a different file.
   - **Hard link:** another name for the same file.
   - **Different file, same name:** names alone never identify a file.
   - **Temporary save file:** an atomic save's temp file.
6. **The edges of knowledge are stated as findings:** history starting mid-life, unknown origin (moved in), unknown destination, monitoring gaps that overlap the file's lifetime, uncertain steps, atomic saves (identity followed by path), and copies (clone flag; original not identified).
7. **The summary paragraph is generated only from the facts above.**

## Consequences
- Reconstructions are reproducible and auditable. The UI's "Evidence" disclosure shows exactly why each step is believed.
- Some honest answers are "unknown". That is intended.
- Candidate detection uses fixed windows (120 s); Phase 9 may tune them with real data.
