# Technical feasibility (Phase 0)

_Date: 2026-12-05. Machine: MacBook Air, Apple M3, macOS 27.2.1 (build 26B131), APFS boot volume.
Toolchain: Apple Swift 6.3.3 (Command Line Tools only — **full Xcode is not installed**)._

## Verdict
**Feasible.** Event-driven monitoring of user-selected folders with FSEvents, combined with snapshot
reconciliation keyed on `(device, inode)`, correctly reconstructed every controlled rename/move scenario
we tested, including the spec's "Assignment.pdf" example, directory renames, atomic saves, Unicode and
case-only renames, and resume after downtime. It also recovered correctly from **real** event drops.

The core limits are fundamental, not bugs: FSEvents does not say which process made a change. It does not
pair the two halves of a rename. It cannot see where a file went after it left the monitored folder. And it
cannot preserve contents that were already overwritten. The product must present these as uncertainty.

## Proof of concept
`poc/fsevents-poc` (SwiftPM CLI, ~1,200 lines incl. tests). See [poc/README.md](../poc/README.md). Results:
[poc/results/scenario-results.md](../poc/results/scenario-results.md).

**Result: 27 PASS, 0 FAIL, 1 INFO**, reproduced in 4 consecutive runs (no flakiness observed).

### What FSEvents gives (verified in the SDK header `FSEvents.h` and by experiment)
| Capability | Status | Evidence |
|---|---|---|
| Per-file events (`FileEvents` create flag) | ✅ | header; all scenarios |
| Inode of each event's item (`UseExtendedData` → `fileID` key) | ✅ | header ("set only if FileEvents"); S03–S06, S25 |
| Document ID (`docID`, `kFSEventStreamCreateWithDocID`) | Available, **not tested** | header |
| Event flags: Created/Removed/Renamed/Modified/InodeMetaMod/XattrMod/Cloned/IsHardlink… | ✅ | S01–S23 |
| Replay of stored history after downtime (`sinceWhen` + `HistoryDone`) | ✅ for `$TMPDIR` on the boot volume | S27 |
| Drop notification (`MustScanSubDirs` + `UserDropped`/`KernelDropped`) | ✅ **occurred for real** | S20 + drop experiment |
| Root moved/deleted notification (`WatchRoot` → `RootChanged`, event id 0) | Available, not tested | header |
| Which process made the change | ❌ not provided | — (needs Endpoint Security, see RESEARCH.md) |
| Pairing of rename old↔new path | ❌ not provided (consecutive IDs are undocumented) | — inferred via inode instead |
| Destination of an item that leaves the watched folder | ❌ | S21 |
| Count of individual writes | ❌ coalesced (200 appends → 2 events) | S18 |
| Previous file contents | ❌ | — |

### Operation-by-operation classification
| Operation | Detected as | How sure | Scenario |
|---|---|---|---|
| Create file / folder | `created` | **Observed** | S01, S11 |
| Modify contents | `modified` | **Observed** | S02 |
| chmod / xattr | `metadata-changed` | **Observed** | S23 |
| Delete (`rm`) | `removed` + "unlinked" | **Observed** that it is gone; **fate unknown** (backups/links may exist) | S07 |
| Rename in same folder | `renamed` | **Inferred-high** (same inode; ItemRenamed on both paths) | S03 |
| Move between folders in scope | `moved` | **Inferred-high** | S04, S05 |
| Rename + move in one burst | `moved` from original name, intermediate name noted | **Inferred-high** | S06 |
| Case-only rename (`readme`→`README`) | `renamed` | **Inferred-high** (needs exact-name check: `lstat` is case-insensitive) | S24 |
| Unicode NFD/NFC, emoji, CJK names | correct | Swift `String` equality is canonical, so NFC/NFD compare equal | S16 |
| Rename folder with contents | one `renamed` + "N descendants moved (implied)" | **Inferred-high**; children get **no** events | S12 |
| Delete folder recursively | one `removed` + "N descendants also gone" | **Observed** | S13 |
| Atomic save (temp file renamed over original) | `replaced`, temp name shown | **Inferred-high**; **inode changes**, so identity continuity is by path | S08 |
| Create then rename before we look | `created` with original temp name | **Inferred-high** (via event `fileID`) | S25 |
| Hard link | `hardlink-created` | **Observed** (IsHardlink flag) | S14 |
| Byte copy | `created` | Observed creation; **copy source not determinable** | S09 |
| APFS clone copy (`FileManager.copyItem`) | `created` + "Cloned" | **Observed** clone flag; source still unknown | S10 |
| Symlink creation (to `/etc`) | `created` (symlink) | **Observed**; target **not traversed** | S15 |
| Same name in two folders | kept apart by inode | — | S17 |
| Move **out** of watched folder (incl. Finder "Move to Trash") | `removed` + "likely moved to Trash or another folder" | **Observed** gone; **destination unknown** | S21 |
| Move **into** watched folder | `moved-into-scope` | **Inferred-low** (source unknown) | S22 |
| Changes while app not running | replayed from FSEvents history | **Observed** (when history is available) | S27 |
| Dropped events | `monitoring-gap` → rescan → inferred results | gap **observed**; per-item results **inferred**; ops between two scans are invisible | S28 (simulated), S20 (real) |
| Inode reuse after delete | not observed in a 500-create probe | **Info only**: do not assume IDs are never reused | S26 |

### Real event drops (important finding)
Deleting files in a tight loop produced genuine `MustScanSubDirs|UserDropped` events:

| Burst | Mode | Raw events received | Drop events | Removals reported |
|---|---|---|---|---|
| 2,000 deletes | raw only (no normalization) | 1,386 | 3 | n/a |
| 10,000 deletes | raw only | 6,319 | 17 | n/a |
| 2,000 deletes | normalize | 876 | 2 | **2,000 / 2,000** |
| 10,000 deletes | normalize | 1,321 | 3 | **10,000 / 10,000** |

According to the header, `UserDropped` means the bottleneck was in our client. Drops happened even with
normalization switched off, so they are not caused by reconciliation cost alone. **Design consequence:** the
rescan path is a normal operating mode, not an edge case. The app must (a) keep the FSEvents callback
minimal and hand batches to a bounded queue, (b) rescan efficiently (indexed snapshot), and (c) show users
when results come from a rescan.

### Measurements (indicative only; formal benchmarks belong to Phase 9)
| Metric | Value | Method |
|---|---|---|
| Idle CPU, 10,101 items watched | 0.02 s CPU in 60 s (≈0.03 %) | `ps -o time` delta, release build, no activity |
| Idle memory, 10,101 items | ≈6.6 MB RSS | `ps -o rss` after 60 s |
| Full scenario suite | peak RSS 12–13 MB, 1.04 s total CPU | `getrusage` |
| 2,000-file create burst | all 2,000 reported, wall time ≈0.9 s incl. fixed 0.6 s wait | S19 |

The snapshot in the PoC is an in-memory dictionary. Memory for very large trees (≥1 M files) is **not
measured** and will need the SQLite-backed design.

## Risks and open questions
| # | Risk | Severity | Mitigation / next step |
|---|---|---|---|
| R1 | Event drops in bursts (observed) | High | Bounded queue, cheap callback, indexed rescans, visible gap events (Phase 2) |
| R2 | Atomic saves change the inode, breaking identity | Medium | Path continuity + `replaced` event; evaluate `docID` / `UF_TRACKED` (Phase 2/5) |
| R3 | SDK header note: *"We no longer issue notifications for deletes or renames for files which have UF_TRACKED set"* (`sys/stat.h`). Impact on FSEvents for tracked documents is **unknown** | Medium | Phase 2 experiment with document IDs |
| R4 | History replay availability differs by volume (external, network, `no_log`) | Medium | Per-volume UUID checkpoints; rescan when unavailable; test external drive (Phase 2/9) |
| R5 | No process attribution | Product | Present as "unknown"; Endpoint Security is optional research only (Phase 8) |
| R6 | Full Xcode not installed | **Blocks Phase 1** | Install Xcode (Mac App Store) before Phase 1 |
| R7 | Sandbox + security-scoped bookmarks + FSEvents not yet tested together | Medium | First task of Phase 1/2: tiny sandboxed app that watches a user-picked folder |
| R8 | Cloud placeholder (dataless) files | Medium | Read `st_flags & SF_DATALESS` (header-verified), never open/hash them (Phase 8) |
| R9 | Inode reuse (not observed, not ruled out) | Low | Combine inode with birth time/size; treat reused match as low confidence |
| R10 | Case-insensitive vs case-sensitive volumes | Low | Exact-name check (implemented); test case-sensitive volume later |

## Not tested in Phase 0 (honest list)
Sandboxed operation, TCC prompts, external/removable and network volumes, cross-volume moves, iCloud
Drive / File Provider folders, real apps' save behaviour (Pages, Word, Xcode), Finder Trash (can be checked
manually with `fgpoc watch`, see poc/README.md), sleep/wake, very large trees, document IDs.
