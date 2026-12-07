# Phase 9 security, privacy and reliability review

_Date: 2026-12-06/07. Method: two independent read-only code audits (security/privacy; concurrency/integrity/lifecycle), each finding then verified against the code before fixing, plus new tests and benchmarks. Threat model: [THREAT_MODEL.md](THREAT_MODEL.md). Performance: [PERFORMANCE.md](PERFORMANCE.md)._

No critical issues were found. The one high-severity issue (a failed COMMIT breaking all later writes) is fixed.

## Findings and outcomes

| # | Severity | Finding (verified) | Outcome | Test |
|---|---|---|---|---|
| C1 | **High** | A failed COMMIT (disk full, I/O, deferred constraint) decremented the transaction depth twice, so every later transaction failed until relaunch | Fixed: depth handled with `defer`; a failed COMMIT always rolls back | `aFailedCommitDoesNotBreakLaterTransactions`, `diskFullKeepsTheWholeBatchForRetry` |
| C2 | Medium | Incident detection copied the whole sliding window and open group for every event (quadratic), inline in the monitoring pipeline; bursts could overflow FSEvents buffers | Fixed: `TimeWindow` (amortised O(1), distinct-path counts); groups and evidence mutated in place | `incidentDetectionOfALargeBurstIsFast` (50,000 events < 5 s), `slidingWindowTrimsAndCountsDistinctPaths`, all incident tests |
| C3 | Medium | Version capture copied files (up to 100 MB) on the store's actor, so the monitor's `enqueue` waited; the queue was unbounded with O(n) dequeue; the quota could overshoot | Fixed: copy runs off the actor; queue capped (10,000 paths, drops counted), O(1) dequeue; quota enforced every 50 captures or every 5 % of the quota | Recovery integration tests |
| C4 | Medium | The first incident could block that folder's pipeline until the user answered the notification-permission dialog | Fixed: delivery runs in its own task | — (UI) |
| C5 | Medium | A checkpoint could be saved while events were being persisted (actor reentrancy), so a crash in that window lost them | Fixed: no checkpoint while emits are in flight; `stop()` waits (bounded) | `afterACrashChangesAreNeitherLostNorDuplicated` |
| C6 | Medium | After a crash, replayed events were stored again (new UUIDs) and could create phantom removed records | Fixed: an event with the same folder, path, kind and raw FSEvents ids is stored once | `replayedEventsAreNotStoredTwice`, crash test |
| C7 | Med-low | Stop during start leaked a running FSEvents stream; a launch could resurrect a removed folder | Fixed: stop flag re-checked by `start()`; `launch` checks the folder still exists | `removingAFolderWhileItStartsLeavesNothingRunning` |
| C8 | Med-low | Quitting had no timeout, and folders stopped serially | Fixed: folders stop concurrently; 8 s watchdog replies to the OS once | — (lifecycle) |
| C9 | Med-low | Retention ran as one long actor call, so all writes queued behind it | Fixed: bounded slices (`maxChunks`), engine yields between slices | `retentionWorksInBoundedSlices` |
| C10 | Med-low | A double "Add Folder" or "Start Session" could create duplicates | Fixed: reserved before the first `await` | `addingTheSameFolderTwiceAtOnceAddsItOnce`, session test |
| C11 | Low-med | A Broadcast subscriber could keep a stale latest value | Fixed: one lock for subscribe/replay and send/deliver | `broadcastNeverLeavesASubscriberOnAnOlderValue` |
| C12 | Low-med | One event failing deterministically blocked every later batch; nothing retried buffered events without new activity | Fixed: failing events are isolated and kept for retry (bounded); a retry timer runs while storage fails and clears the status | `aFailingEventDoesNotHoldBackItsBatch`, `diskFullBuffersEventsShowsItAndRecovers` |
| C14 | **Medium** (found by the new drive test) | FSEvents sends nothing when the monitored folder's own volume is force-detached, so the folder kept showing "Monitoring" | Fixed: each folder's root identity is checked every 5 s; a missing or replaced root triggers the existing unavailable path | `externalDriveDisconnectIsVisibleAndRecovers` |
| C15 | Low (hardening) | Replayed events that the database recognised as duplicates were still passed to the UI, incident rules and versioning | Fixed: `storeNew` returns only newly stored events; only those go on. (The intermittent beta round-0 failure first suspected here turned out to be a test race; see the test plan) | `replayedEventsAreNotStoredTwice` |
| C13 | Low | A Git helper holding the output pipe could hang the reader after a timeout | Fixed: handler-based reads with deadlines; crash vs timeout reported correctly | Git tests |
| S1 | Medium | Clear History left old pages in the WAL until a later checkpoint | Fixed: `VACUUM` + `wal_checkpoint(TRUNCATE)`; `secure_delete=FAST` | `clearHistoryLeavesNoPathsInTheDatabaseFiles` |
| S2 | Med-low | Clear History kept the current file list, and (found during the review) developer sessions with Git paths | Sessions are now cleared too. The file list is needed to keep monitoring and is deleted when a folder is removed; the dialog now says exactly what is kept | same |
| S3 | Med-low | Partial version copies (`.incoming-*`) after a crash were never removed, even by Delete All | Fixed: swept at launch; Delete All removes the whole object tree | `partialVersionCopiesAreCleanedUp` |
| S4 | Low-med | Version capture followed symlinks in intermediate path components | Fixed: `O_NOFOLLOW_ANY` under a canonical root (note: it must not be combined with `O_NOFOLLOW` — macOS returns EINVAL) | `versionCaptureRefusesAFileReachedThroughASymlinkedFolder` |
| S5 | Low | Exported session reports were 0644 | Fixed: saved 0600; the save panel says so | — |
| S6 | Low | Error descriptions (which can contain paths) were logged publicly | Fixed: `.private` | grep audit |
| S7 | Low | Restore `chmod`-ed the temp file by path (could follow a swapped symlink) | Fixed: `fchmod` on the descriptor | restore tests |
| S8 | Low | Git binaries from user-writable locations; `.git` symlink followed | Binaries must be owned by root or the user and not group/world-writable; `.git` checked with `lstat` | `repositoryDiscoveryIsShallowAndSkipsSymlinks` |
| S9 | Info | Version object path trusted the database value | Fixed: 64-hex validation | `versionObjectPathsCannotEscape` |

### Found during release preparation (Phase 10)

| # | Severity | Finding | Outcome | Check |
|---|---|---|---|---|
| R1 | Medium (privacy) | The release binary embedded absolute build paths (`/Users/<name>/Desktop/…`) in its debug map (`N_OSO` stabs). These are invisible to `strings`, but anyone downloading the app could read the builder's user name and folder layout | Fixed: release builds are compiled without debug info (`-gnone`), use `-oso_prefix`, and are stripped with `strip -S`. Builds are now also identical across checkout folders | `verify-release.sh` checks the raw bytes and the symbol table for `/Users/…`, `/private/var/folders/…` and debug-map paths |

### Accepted / not changed

- **Same-user attacker with write access to Homebrew's Git or to monitored folders.** Out of scope for a sandboxed app (see the threat model's residual risks).
- **Snapshot memory grows with tree size** (about 1.3 MB per 1,000 items measured; 145–175 MB at 100,000 files; see PERFORMANCE.md). It is bounded by what the user chooses to monitor; reducing it is a follow-up.
- **Main-window rendering cost.** The window uses tens of MB more than the menu-bar-only state. This is measured and documented, not changed.
- **Sleep/wake.** There are no explicit observers. FSEvents replays changes after wake, and the ticker's wall clock only affects grace periods. Not exercised on real sleep (see the test plan).
- **Corruption recovery removes `-wal`/`-shm`.** Recovery replaces a database that failed `quick_check`. The damaged main file is kept aside, but committed pages still in the WAL are not kept with it. Low frequency; documented.

## Checked and found clean (both audits)

- **SQL:** no value interpolation anywhere.
- **Network:** no networking code or entitlement.
- **Writes:** nothing writes inside monitored folders, except a user-chosen restore or export destination.
- **Persistence:** persist-before-notify ordering holds; checkpoint plus snapshot are saved in one transaction.
- **Migrations:** transactional, with a newer-schema guard.
- **Buffers:** Broadcast buffers are bounded; the FSEvents queue is bounded, with overflow becoming a rescan plus a gap.
- **Main thread:** no synchronous database or filesystem work.
- **Permissions:** database files 0600, folders 0700.
- **Paths:** recovery name sanitising and destination checks.
- **Git:** argument handling uses no shell, and object IDs are validated.

## Permissions review

- **Entitlements:** `app-sandbox`, `files.user-selected.read-write` (restore destinations and report export only) and `files.bookmarks.app-scope`. Nothing else, and unchanged in Phase 9.
- **Launch at login (new):** `SMAppService.mainApp`, off by default, explicit toggle, visible in System Settings › Login Items. No helper, daemon, LaunchAgent or privileged component exists.
- **Permission revocation:** a bookmark that can't be resolved, or a folder that disappears, gives an Unavailable state, a gap and an incident, and the status reads "Limited monitoring".
