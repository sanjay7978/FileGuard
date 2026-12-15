# Performance benchmarks (Phase 9)

_Measured 2026-12-07 on a MacBook Air M3 (Mac15,12, 8 cores, 16 GB), macOS 27.2.1 (26B131), release build of the signed, sandboxed app. These are targets to measure, not guarantees. Raw outputs are in [benchmarks/](benchmarks/)._

## Method

`FileGuard --benchmark` runs inside the sandboxed app on a disposable folder in the app's own container (never a user folder). It never opens the real database. It uses the real components:
- MonitoringEngine (FSEvents), SQLite, incident detection and AppModel;
- the real `MainWindow` views, for the window-open phases.

Command (launched through LaunchServices like a normal app; `caffeinate` plus an in-app assertion prevent idle sleep, and any system sleep marks the run invalid):

```bash
caffeinate -i -s open -n -W --stdout out.json build/FileGuard.app --args --benchmark --files 20000 --idle-seconds 600 --burst 10000
```

The phases run in this order:

1. **Baseline:** create N small files in about 100-file folders, add the folder, and wait for "Monitoring".
2. **Window open:**
   - idle for half the idle time;
   - "ordinary" activity: one edit per second for 60 s, plus a new file every 10 s;
   - burst: create, rename and remove `burst` files as fast as possible.
3. **Window closed** (menu bar only, the usual state): idle for half the idle time, then ordinary activity.
4. **Storage:** bytes per event, a retention pass, and median search times on the resulting database.

How each measure is taken:
- **CPU:** process CPU time (`getrusage`) divided by wall time.
- **Memory:** physical footprint (`task_vm_info.phys_footprint`, what Activity Monitor shows).
- **Main-thread stall:** the longest delay of a 20 ms main-actor heartbeat. Responsiveness phases hold off App Nap, which would otherwise delay the heartbeat itself.

The window-open phases host the real `MainWindow` in an AppKit window, because SwiftUI didn't present its `Window` scene for launches with these arguments.

## Results against the targets

| Target | Measured | Verdict |
|---|---|---|
| < 1 % average CPU during a defined idle benchmark | **0.08 %** (10 min idle, 20,000 files; window open 0.084 %, closed 0.079 %) | Met |
| < 100 MB memory during ordinary monitoring where achievable | **74 MB** with the window closed at 20,000 files; **113 MB** at 100,000 files (was 145–175 MB before the memory follow-up below); about +50 MB with the main window open | Met for ordinary monitoring of up to roughly 80,000 items in the menu bar. **Not met** with the main window open, or at 100,000 items (113 MB) |
| No uncontrolled growth in database size | 691 bytes per event; retention by age and size runs in slices; 100,000 events = 62 MB → 45 MB after age retention (`DatabaseBenchmarks`) | Met (bounded by the user's size and age limits) |
| Responsive UI during ordinary and burst workloads | Longest main-thread stall: 4 ms (ordinary, window closed), 58 ms (ordinary, window open), 58 ms (10,000-file burst, window open). Apple's hang threshold is 250 ms | Met |
| Sub-second common search over 100,000 synthetic events | Former-name search 3.0 ms; broad search 5.9 ms; 2-character search 4.9 ms; one file's history 3.1 ms; deep page 0.9 ms | Met |

### Other measurements (20,000-file run)

- **Baseline scan:** 20,201 items in 0.51 s.
- **Ordinary editing CPU:** 2.6 % with the window closed, 8.3 % with it open (one change every second, continuously).
- **Burst of 30,000 file operations** (10,000 create + rename + remove):
  - written by the script in 3.7 s;
  - everything FileGuard records about it is stored 8.7 s after the burst started: 39,936 events, mostly "Briefly existed", which is correct for files created and removed within the grace period;
  - 0 gaps, 0 dropped batches, CPU while processing 87 % of one core.
- **Large tree:** see below.

## Before / after the Phase 9 fixes

| Measure | Before | After | Cause |
|---|---|---|---|
| Incident detection, 40,000-removal burst (unit benchmark, debug build) | 11.9 s, quadratic | 0.43 s, linear (10k / 20k / 40k = 0.11 / 0.21 / 0.43 s) | Windows and groups were copied on every event (`dict[key]!` mutation, plus array concatenation) |
| Burst of 30,000 operations, all stored | 21 s | 8.7 s | Same (detection runs inline in the pipeline) |
| Ordinary editing, window open | 13.7 % CPU | 7–8 % | Every event re-rendered the window: UI updates are now coalesced (events every 0.5 s, folder counters every 1 s), and the Dashboard assigns only real changes |
| Ordinary editing, window closed | 15 % (first measurement wrongly kept a closed view alive) | 2–2.6 % | Benchmark fix plus coalescing |

## Large tree (100,000 files)

From [benchmarks/phase9-large-tree.json](benchmarks/phase9-large-tree.json) (`--files 100000 --idle-seconds 60 --burst 1000`; no sleep during the run):

| Measure | 100,000 files |
|---|---|
| Baseline scan (101,001 items) | 2.8 s |
| Idle CPU | 0.09 % with the window closed, 0.19 % with it open |
| Ordinary editing CPU | 4.9 % with the window closed, 10.9 % with it open |
| Memory | 145 MB idle with the window closed, 175 MB while editing; 223 MB editing with the window open; 236 MB burst peak |
| Longest main-thread stall | 4 ms with the window closed, 58–64 ms with it open |
| Search (name) | 0.05 ms median |

**The < 100 MB memory target is not met for very large trees.** The in-memory snapshot (one entry per item, with path and identity indexes) costs about **1.3 MB per 1,000 monitored items**. Measured footprints with the window closed:
- about 57 MB at 2,000 items;
- 74–85 MB at 20,000;
- 145–175 MB at 100,000.

So the target holds up to roughly 50,000–60,000 monitored items. Reducing this, for example by interning path components or keeping the snapshot in SQLite only, is recorded as a follow-up; it was not attempted in Phase 9.

## Known limits

- The in-memory snapshot grows with the number of monitored items: about 1.3 MB per 1,000 items (measured above), on top of a baseline of about 16 MB. A full checkpoint of 100,000 entries takes 0.34 s (delta 1.8 ms).
- The main window adds about 50–60 MB while open.
- Memory reached during a burst is not all returned to the system immediately (allocator high-water mark).
- Measured on one machine and one macOS version. FSEvents coalescing, and therefore event counts, vary with timing.

## Memory follow-up after 0.1.0-beta.1 (2026-12-15)

**Cause, found with `heap` and `sample`:**
- At 100,000 items, the snapshot itself was only about 55 MB.
- The rest was memory the allocator had freed but not returned to the system: after baseline scans, bursts and full checkpoint saves.
- Each event batch also copied the whole snapshot. `FolderMonitor` held a second reference to the normalizer while mutating it, so Swift's copy-on-write duplicated every dictionary.

**Changes:**
- **Compact snapshot layout.** Entries are stored without their path (the path is the key). Hard links go in a side table instead of a set per item. Capacity is reserved up front. Parent paths are computed without `NSString`. The snapshot alone fell from 843 to 489 bytes per item (measured in a fresh process).
- **Sole ownership while mutating.** `FolderMonitor` sets `normalizer = nil` while it changes the normalizer, so nothing is copied.
- **Memory relief.** `MemoryRelief.releaseIfDue()` calls the supported `malloc_zone_pressure_relief`, rate-limited to every 10 s at most. It runs after the baseline scan, after full checkpoint saves, and after a burst has been handled.

**Results** (same harness and Mac; raw data in [benchmarks/](benchmarks/)):

| Measure | Before | After |
|---|---|---|
| 100,000 files, idle, window closed | 145 MB | **113 MB** |
| 100,000 files, ordinary editing, window closed | 175 MB, 4.9 % CPU | **113 MB, 1.9 % CPU** |
| 100,000 files, ordinary editing, window open | 223 MB, 10.9 % CPU | **161 MB, 8.9 % CPU** |
| 100,000 files, baseline scan | 2.8 s | **0.95 s** |
| 20,000 files, ordinary editing, window closed | 84.5 MB, 2.6 % CPU | **74 MB, 1.8 % CPU** |
| 20,000 files, ordinary editing, window open | 133 MB | **122 MB** |
| 20,000 files, idle CPU (window open / closed) | 0.08 % / 0.08 % | 0.11 % / 0.27 % (still under 1 %; run-to-run variation) |

**Still not met:**
- **< 100 MB at 100,000 items:** 113 MB with the window closed. The snapshot is about 55 MB; the rest is app and framework memory.
- **With the main window open:** about +50 MB.
- **Burst peaks:** still high (up to about 315 MB at 100,000 items for a few seconds) before the memory is returned.

**Measurement note:** the window-closed phases run without holding off App Nap, by design: it measures the usual state. App Nap delays the benchmark's own 20 ms heartbeat, so a large "stall" there (822 ms in one 20,000-file run, 4 ms in another) reflects timer coalescing in a windowless app, not a frozen UI. Responsiveness figures come from the window-open phases, which hold App Nap off: 87 ms or less.
