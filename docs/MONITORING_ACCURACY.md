# Monitoring accuracy and limitations (Phase 2)

This document states what FileGuard's monitoring engine can and cannot tell you. It is based on the Phase 0 experiments and on the Phase 2 automated tests (`scripts/test.sh`, 99 tests, all passing on 2026-12-05). The UI and later phases must not claim more than what is written here.

## How to read FileGuard's conclusions
| Label | Meaning | Example |
|---|---|---|
| **Observed** | A macOS event flag and the file's current state agree | `created` with a Created flag |
| **Inferred (high)** | Reasoned from strong evidence, usually the same file identity (device + inode) | rename/move, atomic save, modification found by a rescan |
| **Inferred (low)** | Plausible but ambiguous, or the source/destination is unknown | moved in from outside, item found by a rescan with no event |
| **Monitoring gap** | A period where the record may be incomplete. Always shown, never hidden | dropped events, pause, folder unavailable |

The **observation time** is when FileGuard processed the change, not when it happened. A file's own modification time is stored separately (`modifiedAt`).

## What is detected, and how reliably
| Operation | Result | Confidence | Verified by |
|---|---|---|---|
| Create file / folder | `created` | Observed | unit + real FSEvents |
| Modify contents | `modified` (size before → after) | Observed (inferred-high without the flag) | unit + real |
| Permissions / xattrs | `metadata-changed` | Observed | unit |
| Rename in place, incl. case-only and Unicode NFC/NFD | `renamed` | Inferred-high (same identity) | unit + real |
| Move between folders being monitored | `moved` | Inferred-high | unit + real |
| Rename + move in one burst | `moved` from the original name; intermediate name noted | Inferred-high | unit |
| Folder rename with contents | one `renamed`; contents implied, paths updated | Inferred-high | unit + real |
| Folder delete with contents | one `removed` with a count of items inside | Observed (gone) | unit |
| Atomic save (temp file renamed over original) | `replaced` | Inferred-high | unit + real |
| Hard link | `hardlink-created` | Observed / inferred-high | unit |
| APFS clone copy | `created` + "APFS clone" note | Observed (source unknown) | unit (+ Phase 0) |
| Move **out** of the folder (including Finder's Move to Trash) | `removed` + "likely Trash or another folder" | Observed (gone); **destination unknown** | unit |
| Delete (`rm`) | `removed` + "unlinked; not proof the data is unrecoverable" | Observed (gone); **fate unknown** | unit + real |
| Move **in** from outside | `moved-into-scope` (each item inside too) | Inferred-low | unit |
| Changes while FileGuard was not running | replayed from macOS's event history, then verified by a rescan | Observed if replayed; inferred plus a `history-incomplete` gap if only the rescan found them | real |
| Dropped events (macOS or FileGuard's queue) | `monitoring-gap` + rescan; resulting events are labelled as reconstructed | Gap observed; changes inferred | unit + real (genuine drops seen) |

## What FileGuard cannot know (by design of macOS)
1. **Which app or process made a change.** FSEvents does not report it. FileGuard never guesses (Endpoint Security is optional research for Phase 8).
2. **Where an item went after leaving the monitored folder,** or where an item that arrived came from.
3. **Whether removed data is really gone.** Backups, copies, the Trash or other hard links may still have it. "Removed" never means "permanently deleted".
4. **Every individual write.** macOS merges events: 200 quick writes can show up as 2.
5. **The exact order and time of operations that happened between two looks** (merged events, rescans, downtime).
6. **The source of a copy.** A copy is a new file; an APFS clone is flagged, but the original is not identified.
7. **Previous file contents.** Events arrive after the change. Versioning is Phase 7 and opt-in.

## Situations that reduce accuracy
| Situation | What FileGuard does | Residual uncertainty |
|---|---|---|
| Large bursts (thousands of changes per second) | macOS drops events (seen in tests: up to 7 drop notices for 10,000 operations). FileGuard rescans and reconciles | Operations between scans are merged (e.g. a create + delete in between is invisible) |
| FileGuard's own queue full (default 1,024 batches) | Drops the batch, records a `queue-overflow` gap, rescans | Same as above |
| Paused by the user | Nothing recorded. On resume the folder is re-baselined and the gap shows how many items differed (ADR-0008) | Individual changes during the pause are intentionally not recorded |
| Folder deleted, moved, or its disk disconnected | Folder shown as **unavailable** (not "deleted"); retried every 15 s; history resumed from the checkpoint when it returns | Changes on the disk while it was away are found by verification, not replayed, if the volume doesn't keep history |
| Unreadable subfolder | `inaccessible-items` gap; previous knowledge of its contents kept, not reported as removed | Changes inside it are invisible |
| Checkpoint unusable (different volume database, IDs wrapped) | `checkpoint-invalid` gap and a new baseline | Changes since the last run are unknown |
| Atomic saves | Shown as `replaced`; history continues by path | The file's identity changes. Document IDs, which may track saves, are not used yet |
| Inode reuse | Not observed on APFS in tests, and not ruled out | A reused identity could cause a wrong rename match. Planned mitigation: check birth time (Phase 5) |
| Network volumes | Not tested. FSEvents only sees changes made by this Mac | Changes made by other computers are invisible |
| Cloud placeholders | Detected via `SF_DATALESS`. Never opened or hashed | Provider-specific states are not interpreted yet (Phase 8) |

## Safety properties (tested)
- **No writes inside monitored folders:** the tree fingerprint is identical before and after a full start/pause/resume/stop cycle.
- **Symlinks are never followed:** a link to `/usr/share` inside the folder is recorded as a link only.
- **Folder overlap is refused:** FileGuard's own data folder, `/`, nested or duplicate folders, and missing folders cannot be added.
- **Least privilege:** the app is sandboxed with read-only access to folders the user picks. The in-app `--self-test` verifies FSEvents and bookmarks inside the sandbox.

## Indicative measurements (MacBook Air M3, macOS 27.2.1; not formal benchmarks)
| Measurement | Result |
|---|---|
| 5,000 creates + 5,000 deletes, every item accounted for | ≈2.0–2.3 s (3 runs), with up to 7 genuine macOS drop notices reconciled |
| Baseline scan, 20,101 items | 0.14 s |
| Checkpoint for 20,101 items | 4.4 MB; save 0.12 s, load 0.25 s |
| Sandboxed app idle, engine running | 0.00 s CPU over 30 s; ~90–100 MB RSS (mostly the SwiftUI baseline) |

Formal benchmarks (100k-item trees, 10-minute idle, search latency) are Phase 9.

## Investigation (Phase 5)
| Question | What FileGuard can answer | Limits |
|---|---|---|
| Where is it now? | Verified on disk by path **and** identity, or found elsewhere through its identity | Only for folders monitored right now; otherwise "can't verify" |
| What was it called before? | Every name and path it had while monitored | Nothing before FileGuard first saw it |
| How did it get here? | Its own events, plus folder renames/moves that carried it (cited) | Steps lost to retention are reported missing, not reconstructed |
| Did it move to another monitored folder? | Linked when the same identity appears within 120 s | A link, not a merge; shown as related |
| Did it move to another disk, or was it copied? | Only "possible match" (same name and size, nearby in time) | Never confirmed; identity differs across volumes |
| Is this the same file as one with the same name? | No — names never identify files | Different identities are always kept apart |
| Was the identifier reused? | Flagged; a file that returns by a move is "probably the same" (low confidence) | Cannot be proven either way |

## Incidents (Phase 6)
- Incidents describe **what** changed (counts, span, how files left), never **who** did it.
- "Removed" counts include moves to the Trash and moves out of the folder; the explanation separates moved-out, unlinked and unknown.
- Thresholds count distinct files per sliding window, using FileGuard's observation times. Changes caught only by a rescan after a gap may arrive bunched together.
- Unusual activity compares against the folder's own recent average. It is inactive until about 24 h of history exists.
- Detection exclusions stop alerts only; the changes are still recorded.

## Recovery and versions (Phase 7)
- Availability labels are a best assessment, never a guarantee.
  - "The file still exists" means the file was checked on disk at that moment.
  - "It may be in the Trash" is low-confidence: leaving the folder looks the same whether it went to the Trash or to another folder.
- FileGuard cannot see inside the Trash or Time Machine; both are guided.
- Versions hold the content a file had *after* each change FileGuard observed. Missing are:
  - content from before versioning was on or before FileGuard first saw the file;
  - intermediate saves that FSEvents coalesced;
  - files that changed while being copied (the next change is captured);
  - sensitive files, cloud placeholders and oversized files (skipped by design).
- Restored files are verified by SHA-256 against their source. A failed check is reported and recorded; it is never hidden.

## Developer sessions and cloud (Phase 8)
- A session report lists only changes FileGuard observed and stored between start and stop, at observation times.
  - Changes made during a monitoring gap may be missing or summarised by a rescan; overlapping gaps are listed.
  - "Stop" waits 1.5 s for in-flight events. A change made in the last instant may still fall after the end.
- FileGuard never says which app, tool or AI agent made a change. FSEvents carries no process information (ADR-0016).
- Git comparison reflects `git status` at two moments. Files changed and reverted in between, or ignored by Git, are visible only through FileGuard's own events. Files ignored only by a global ignore file may show as untracked (the sandbox can't read the user's global Git config).
- Cloud: "Local copy removed (still in folder)" is observed (the `SF_DATALESS` flag set on the same file); it is not a deletion.
  - Whether a provider synced a removal to the cloud, or finished uploading, is inferred or unknown unless macOS reports it.
  - Provider names come from folder locations; account names are not shown.

## Reliability properties (Phase 9, tested)
- **Exclusions you add** ("Ignored items") are never recorded.
  - Changing the list rescans each folder with a new baseline.
  - Changes to items that you exclude and later include again are unknown from before the change (no events are invented for them).
- **After an unexpected quit or crash,** FileGuard resumes from its last checkpoint.
  - macOS replays the raw events since then. Events already stored are recognised by their raw FSEvents IDs and are not stored twice.
  - Changes made while FileGuard wasn't running are found by the replay or the verification rescan.
- **When FileGuard's disk is full,** changes are kept in memory (up to 100,000 events) and retried every 5 seconds. The status shows "Limited monitoring" until they are saved. Overflow beyond that is recorded as a gap.
- **When an external drive is disconnected,** the folder becomes Unavailable, with a gap and an incident. When it is reconnected, monitoring resumes and the gap is closed.
- **After sleep or App Nap,** FSEvents delivers changes made in the meantime. Timers (removal grace periods) may run later, so a removal can be recorded a little later than it was observed. Real sleep/wake was not exercised in tests (see TEST_PLAN).
