# FileGuard beta — tester guide

Thank you for testing FileGuard! This is an **early beta**. Please use it on folders you care about, but don't rely on it as your only safety net. Keep using Time Machine or another backup.

## What FileGuard is
A privacy-first "black box recorder" for folders you choose. It records when files are created, changed, renamed, moved or removed, lets you find a file by any name it ever had, explains what happened to it, and alerts you when something unusual happens (for example 50 files disappearing within 30 seconds).

**What it is not:** an antivirus or a backup. It never deletes, moves, blocks or changes anything, and it can't bring back data by itself.

## Privacy
- It watches **only** folders you pick.
- It records names, locations, sizes and times — **never file contents**.
- Everything stays on your Mac. FileGuard has no network access.
- Your data lives in `~/Library/Containers/io.github.sanjay7978.fileguard/` and is readable only by your user account. Settings › History › Clear History erases it.

## Requirements
- macOS 15 or later (tested on Apple Silicon)
- Xcode Command Line Tools (`xcode-select --install`), to build from source

## Install (from a beta DMG or ZIP, if you received one)
1. Check the download: `shasum -a 256 -c SHA256SUMS` (each line should say `OK`).
2. Open the DMG and drag **FileGuard** to Applications (or unzip and move **FileGuard.app** there).
3. The beta isn't notarized. The first time, macOS blocks it: click **Done**, then go to **System Settings › Privacy & Security** and click **Open Anyway**. On macOS 15+, Control-click › Open no longer works for this.

Step-by-step with troubleshooting: [INSTALL.md](INSTALL.md).

## Install (from source)
```bash
git clone https://github.com/sanjay7978/FileGuard.git
cd FileGuard
scripts/test.sh            # optional: runs the automated tests (~10 s)
scripts/build-app.sh       # builds build/FileGuard.app
open build/FileGuard.app
```
A build you make yourself opens directly (it carries no download quarantine). You can also move `build/FileGuard.app` to `/Applications`.

Want to look around safely first? Run `open build/FileGuard.app --args --demo`. Demo mode uses simulated data that is clearly labelled and never saved.

## Set up (2 minutes)
1. On first launch, read the welcome screen, then **Choose a Folder…**. Start with something like a project or assignments folder, not your whole home folder.
2. Optional: create a practice folder with `scripts/create-test-workspace.sh` (it makes `~/FileGuardTestWorkspace` with sample files).
3. A shield appears in the menu bar. That's FileGuard running.

## Things to try (please report what you see)
| # | Task | What should happen |
|---|---|---|
| 1 | Rename a file, then move it into a subfolder (in Finder) | Activity shows "Renamed" and "Moved" with an *Inferred* badge |
| 2 | ⌘3 Find a File: type the file's **old** name | It's found at its new location, with "Previously named …" |
| 3 | Select it, then look at the details panel on the right | "It's in the folder — verified just now", a timeline, and an Evidence disclosure for each step |
| 4 | Move a file to the Trash | It shows "Left the monitored folder" — never "deleted" |
| 5 | Save a document in TextEdit or Pages | Often shows as "Replaced" (apps save by swapping files) |
| 6 | Pause from the menu bar, change something, resume | A "Monitoring paused" gap shows how many items changed |
| 7 | In the practice folder, select 60+ files and move them to the Trash at once | One incident "60 files removed…", and one notification |
| 8 | Open Incidents (⌘5): read the explanation, then **Reviewed** or **Dismiss…** | The incident moves out of Open; dismissing can ignore that location in future |
| 9 | Settings › Alerts: raise or lower a threshold and Save | New activity follows the new threshold |
| 10 | Quit FileGuard (⌘Q), change files, reopen | Changes made while it was closed appear, and history is still there |

## What we'd love to hear
- Did anything **alert when it shouldn't**, or **not alert when it should**? (Include the numbers in the incident text.)
- Were any explanations confusing, or did any sound more certain than they should?
- Could you find a renamed or moved file? How long did it take?
- Did FileGuard slow your Mac (Activity Monitor › CPU / Memory)?
- Crashes or freezes: what you were doing, plus macOS version and Mac model.

**How to report:** open an issue at https://github.com/sanjay7978/FileGuard/issues. Please don't include private file names you'd rather not share; describe them generically instead.

Useful diagnostics (optional; contains no file paths):
```bash
log show --last 30m --predicate 'subsystem == "io.github.sanjay7978.fileguard"' --style compact | grep -v private > fileguard-log.txt
```

## Known limitations
- FileGuard can't tell **which app** changed a file, or **where** a file went after it left the folder.
- "Removed" means "no longer in the folder" — check the Trash or your backup before assuming it's gone.
- Alert thresholds are starting points; big legitimate clean-ups can trigger alerts. Tune them in Settings › Alerts.
- "Unusually high activity" needs about a day of history first.
- Recovery and Developer Sessions are not available yet (shown as "Coming later").
- Not yet tested: external drives, network shares, iCloud Drive folders, sleep/wake.

## Uninstall
1. Quit FileGuard (menu bar shield › Quit).
2. Delete `FileGuard.app`.
3. To remove all its data:
   ```bash
   rm -rf ~/Library/Containers/io.github.sanjay7978.fileguard
   ```
