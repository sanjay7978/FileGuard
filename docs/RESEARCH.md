# Research notes (Phase 0)

Each claim has a confidence tag:
- **[V-SDK]**: verified in the installed macOS SDK headers.
- **[V-EXP]**: verified by the PoC experiment on this Mac.
- **[DOC]**: from Apple documentation or other sources found during research.
- **[UNVERIFIED]**: background knowledge that has not been checked yet. It must be validated before we rely on it.

## 1. FSEvents
- FSEvents is a user-space API delivered by the `fseventsd` daemon. It reports **paths that changed**, with flags. It does not report the operations themselves. **[V-SDK]**
- `kFSEventStreamCreateFlagFileEvents` (10.7+) gives per-file events. Without it, you only get directory-level events. **[V-SDK]**
- `kFSEventStreamCreateFlagUseExtendedData` (10.13+, requires `UseCFTypes`) delivers a dictionary per event with `path` and `fileID` (inode). `docID` is added with `kFSEventStreamCreateWithDocID` (10.15+). **[V-SDK]**
- Flags within a batch are **coalesced** per path. For example, 200 appends produced 2 events, and a path can carry `Created|Renamed|Removed` together. Flags show what happened to a path at some point, not the order. Never trust flags alone; re-check state with `lstat`. **[V-EXP]**
- A rename produces `ItemRenamed` on **both** the old and the new path, with the same `fileID`. FSEvents does not pair them. Consecutive event IDs are mentioned on Apple's mailing list but are not documented, so we pair by inode instead. **[V-EXP] [DOC]**
- Moves out of the watched tree produce only the old-path event. Moves into it produce only the new-path event. **[V-EXP]**
- Renaming a directory does **not** produce events for its children. **[V-EXP]**
- `MustScanSubDirs` (+ informational `UserDropped`/`KernelDropped`) means events were lost and you must rescan recursively. The header says the client is "more likely" the bottleneck. This happened on this Mac with bursts of ≥2,000 deletes. **[V-SDK] [V-EXP]**
- `EventIdsWrapped`: old IDs are invalid for `sinceWhen`. **[V-SDK]**
- `RootChanged` (requires `WatchRoot`) has event ID 0 and fires when the watched folder or one of its parents is moved or deleted. **[V-SDK]**
- `Mount`/`Unmount` fire when volumes are mounted under watched paths. The header warns against recursive scans of non-local filesystems; check `MNT_LOCAL` via `statfs`. **[V-SDK]**
- **Checkpoints:** `sinceWhen` replays stored history, ending with a `HistoryDone` sentinel. Event IDs are only valid together with the volume's FSEvents database UUID (`FSEventsCopyUUIDForDevice`). `FSEventStreamCreateRelativeToDevice` gives per-device IDs. `kFSEventStreamCreateFlagFullHistory` (10.15+) avoids skipped historical events near an unclean restart. **[V-SDK]** Replay worked for a folder under `$TMPDIR`. **[V-EXP]**
- `IgnoreSelf` / `MarkSelf` can exclude or tag our own process's events. FileGuard should never write into monitored folders anyway. **[V-SDK]**
- `UF_TRACKED` note in `sys/stat.h`: *"We no longer issue notifications for deletes or renames for files which have UF_TRACKED set."* It is unclear which notification channel this refers to. **[V-SDK]** Its impact on FSEvents is **[UNVERIFIED]**.
- Network volumes: FSEvents only sees changes made by this Mac, not by other clients of the share. **[UNVERIFIED]**

## 2. File identity on APFS
- Inode (`st_ino`) together with device (`st_dev`) identifies an item while it exists. Identity survives rename/move **within one volume**. **[V-EXP]**
- **Atomic saves change identity.** Writing a temp file and renaming it over the original gives the path a new inode. Many apps save this way. **[V-EXP]** Apple's document ID (`docID`, `UF_TRACKED`) is designed to survive safe-saves. **[UNVERIFIED]** Phase 2 must test this.
- Hard links share an inode, and `st_nlink > 1`. FSEvents marks them `IsHardlink`. **[V-SDK] [V-EXP]** On APFS, directories cannot be hard-linked. **[UNVERIFIED]**
- Clones (`clonefile`, used by `FileManager.copyItem` on APFS) get a **new** inode and the `ItemCloned` flag. **[V-EXP]**
- Inode reuse: none seen in 500 creates after a delete. **[V-EXP]** Not ruled out, so FileGuard must not assume IDs are unique over time.
- Cross-volume "move" = copy + delete. The new item has a new device and inode, so it cannot be linked to the original with certainty. **[UNVERIFIED]** It was not tested because no second volume was used.
- The default APFS volume is case-insensitive, so `lstat("readme.txt")` succeeds after renaming it to `README.txt`. An exact-name directory listing check is required. **[V-EXP]**
- APFS preserves Unicode normalization but is insensitive to it. Swift `String ==` is canonical-equivalence based, so NFC/NFD forms compare equal. **[V-EXP]**

## 3. Symbolic links
- `lstat` and the scanner never follow symlinks. A symlink to `/etc` inside the watched folder did not cause traversal. **[V-EXP]**
- FSEvents watches the real path. Watched roots should be resolved with `realpath` (for example, `/var` → `/private/var`). **[V-EXP]**

## 4. Sandbox, TCC and bookmarks
- **App Sandbox:** a sandboxed app can access a folder the user picks in `NSOpenPanel` (`com.apple.security.files.user-selected.read-only`). It keeps access across launches with app-scoped **security-scoped bookmarks** (`com.apple.security.files.bookmarks.app-scope`). **[UNVERIFIED]** Whether FSEvents works on bookmark-resolved folders inside the sandbox is **[UNVERIFIED]**. This is risk R7.
- **TCC:** Desktop, Documents, Downloads, iCloud Drive, removable and network volumes are protected. A folder chosen by the user in an open panel is treated as consent. **[UNVERIFIED]** Full Disk Access is not needed if the user selects each folder. **[UNVERIFIED]**
- `~/.Trash` is believed to require Full Disk Access to list. **[UNVERIFIED]** FileGuard should guide the user to the Trash in Finder instead of reading it.
- **Least privilege:** read-only access to user-selected folders, no FDA, no root, no helper daemon.
- **Distribution:** sandboxing is required for the Mac App Store. Outside the store, Developer ID signing + notarization is needed for Gatekeeper. A sandboxed build is still recommended (ADR-0003). **[DOC] [UNVERIFIED]**

## 5. Process attribution
- FSEvents gives no process info. The `OwnEvent` flag only identifies our own process. **[V-SDK]**
- **Endpoint Security** provides process-attributed file events (rename, unlink, write, …) via a system extension. It requires the `com.apple.developer.endpoint-security.client` entitlement, which Apple grants on request, plus user approval and Full Disk Access. **[DOC] [UNVERIFIED]** An Apple Developer Forums thread discusses FSEvents vs Endpoint Security for audit products ([link](https://developer.apple.com/forums/thread/838634)). Conclusion: out of MVP scope, optional research in Phase 8.
- `lsof`/`proc_pidinfo` polling can only catch open handles at the moment of sampling. It is unreliable and too expensive, so FileGuard will not use it.

## 6. Recovery sources
- **Trash:** Finder "Move to Trash" is a rename into `~/.Trash`. It appears as "left scope" (S21-like). FileGuard can only *suggest* checking the Trash. **[V-EXP for the rename part]**
- **Time Machine:** there is no public API for browsing backups. **[UNVERIFIED]** The `tmutil` CLI exists, and local APFS snapshots exist (Apple: kept up to 24 h or until space is needed, only when Back Up Automatically is on, see [Apple support](https://support.apple.com/guide/mac-help/mh35933/mac)). FileGuard should guide users to "Browse Time Machine backups" rather than integrate with it.
- **macOS document versions** (`NSFileVersion`, `/.DocumentRevisions-V100`): auto-save versions kept by apps that support them. They could be a recovery source via the public `NSFileVersion` API. **[DOC]** Tools exist that expose them (Revisionist, Version Control). Evaluate in Phase 7.
- **FileGuard-managed versions:** these are only possible if FileGuard copies a file *before* it changes. FSEvents fires *after* a change, so FileGuard can only copy each new version after it appears, and the version just overwritten is already gone. This is a fundamental limitation, and the UI must say so.

## 7. External volumes and cloud files
- Each volume has its own FSEvents database and UUID. Removable volumes may not keep history (for example, `.fseventsd/no_log`, or FAT/exFAT). **[UNVERIFIED]**
- `Unmount` + a missing root should be shown as "volume unavailable", not "files deleted".
- **Cloud placeholders:** iCloud Drive and File Provider "dataless" files have `SF_DATALESS` in `st_flags`. **[V-SDK]** `lstat` does not download them. **[UNVERIFIED but by design]** Opening or hashing them would trigger a download, so FileGuard must never hash dataless files. URL resource keys (`ubiquitousItemDownloadingStatus`) can describe cloud state. **[UNVERIFIED]**

## 8. Features needing special entitlements
| Feature | Entitlement | Needed for MVP? |
|---|---|---|
| User-selected folder access (sandbox) | `com.apple.security.files.user-selected.read-only` | Yes |
| Persistent folder access | `com.apple.security.files.bookmarks.app-scope` | Yes |
| Write restored files to a user-chosen destination | `…user-selected.read-write` (only on the destination) | Phase 7 |
| Process attribution | `com.apple.developer.endpoint-security.client` (Apple approval) | No |
| Launch at login | none (`SMAppService.mainApp`) **[UNVERIFIED]** | Phase 9 |
| Notifications | none (user permission prompt) | Phase 6 |
