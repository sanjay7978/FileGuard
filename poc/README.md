# FileGuard Phase 0 — FSEvents proof of concept (`fgpoc`)

**Disposable.** This is a throw-away experiment that validates the monitoring approach. It is not
part of the app, and Phase 2 will re-implement the ideas properly (persisted, tested, bounded).

## What it does
1. Takes a baseline **snapshot** of ONE folder you choose (metadata only via `lstat`; never reads file contents, never follows symlinks).
2. Opens an **FSEvents** stream with file-level events + extended data (inode per event).
3. **Reconciles** each batch: compares old snapshot vs current state of touched paths, matches items by
   `(device, inode)` and prints normalized events with a confidence label:
   - `observed` — FSEvents flag and current state agree.
   - `inferred-high` / `inferred-low` — reasoning from identity/state (e.g. same inode at new path ⇒ rename).
   - `monitoring-gap` — FSEvents told us events were dropped; a rescan follows and everything after it is inferred.
4. Holds disappeared items for a 1 s grace period (the other half of a move may arrive later) and then reports
   `removed` **without claiming the file was permanently deleted**.

It never writes inside the watched folder. `--state` (optional checkpoint) must be outside it.

## Requirements
macOS 15+ and the Xcode Command Line Tools (`swift --version` must work). Full Xcode is not needed for the PoC.

## Build
```bash
cd poc/fsevents-poc && swift build -c release
```

## Run the automated scenarios (recommended first)
Creates a fresh folder under `$TMPDIR`, runs 28 scripted scenarios, deletes the folder.
```bash
./.build/release/fgpoc scenarios --report ../results/scenario-results.md
```
Expected: `27 passed, 0 failed, 1 informational` (takes ~40 s).

## Watch a folder by hand
Use a **new, empty test folder** — not Desktop/Documents/Downloads. The tool refuses `/` and your home folder.
```bash
mkdir -p ~/FileGuardTest
./.build/release/fgpoc watch ~/FileGuardTest            # add --raw to also see raw FSEvents
```
In a second Terminal window, try:
```bash
cd ~/FileGuardTest
echo hi > a.txt                 # CREATED (observed)
echo more >> a.txt              # MODIFIED (observed)
mv a.txt b.txt                  # RENAMED (inferred-high)  a.txt → b.txt
mkdir sub && mv b.txt sub/      # MOVED (inferred-high)
rm sub/b.txt                    # REMOVED (observed) + "unlinked … not proof the data is unrecoverable"
```
Also try in Finder: rename a file, drag it into a subfolder, **Move to Trash** (reported as removed with
"likely moved to Trash or another folder"), and save a document in TextEdit (often reported as REPLACED = atomic save).

Press Ctrl-C to stop. Checkpoint/resume:
```bash
./.build/release/fgpoc watch ~/FileGuardTest --state /tmp/fgpoc-state   # Ctrl-C, change files, run again
```
The second run replays what changed while it was stopped (`HISTORY-REPLAYED`).

`--no-normalize --raw` prints raw events only (used for the drop experiment).

Clean up: `rm -rf ~/FileGuardTest /tmp/fgpoc-state`.

## Source map
| File | Purpose |
|---|---|
| `Model.swift` | Raw event, flag table (from SDK header), lstat metadata, normalized event + confidence |
| `EventStream.swift` | FSEventStream wrapper (create flags, callback decoding, flush/stop) |
| `Snapshot.swift` | Baseline scan (no symlink traversal) |
| `Normalizer.swift` | Reconciliation algorithm — the important part |
| `Watcher.swift` | Startup ordering, checkpoints, gap simulation hooks |
| `Scenarios.swift` | Automated controlled tests |
