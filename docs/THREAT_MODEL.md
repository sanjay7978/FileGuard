# FileGuard threat model (Phase 9)

_Date: 2026-12-07. Scope: FileGuard 0.1 (sandboxed, ad-hoc signed, local only). Method: assets → trust boundaries → threats (STRIDE-style) → mitigations, each tied to code and tests. Review again before any change to entitlements, distribution or data handling._

## What FileGuard is (security-relevant facts)

- **Native app.** A sandboxed macOS app (`app-sandbox`) with only these entitlements:
  - `files.user-selected.read-write`: folders and files the user picks in an open or save panel;
  - `files.bookmarks.app-scope`.

  It has no network entitlement, no Full Disk Access, and no helper, daemon, kernel extension or privileged component.
- **What it reads.** Only names and metadata in folders the user explicitly chose: FSEvents plus `lstat`/`readdir`.
- **When it reads file contents.** Only in three cases:
  - opt-in versioning, per folder, with a consent alert;
  - hashing during a restore the user started;
  - read-only `git status` when the user enables Git comparison for a session.
- **Storage.** Everything is kept in the app container (`~/Library/Containers/io.github.sanjay7978.fileguard/Data/Library/Application Support/FileGuard`), in a 0700 folder: a SQLite history (0600, WAL) and version copies (0600 files in 0700 folders).
- **Writes outside the container happen only after an explicit user action:**
  - a restore to a destination folder the user picked;
  - an exported session report, to a location the user picked (saved 0600).

## Assets

| Asset | Why it matters |
|---|---|
| A1. History: file paths, names and timestamps | Reveals private activity (documents, projects, health and tax files…) |
| A2. Version copies (file contents) | Full contents of user files |
| A3. User files in monitored folders | Must never be modified, deleted or overwritten by FileGuard |
| A4. Restore destinations | A restore must never overwrite or be redirected |
| A5. Integrity of the record | Users rely on it to reconstruct what happened |
| A6. The user's Mac (resources, other apps) | FileGuard must not degrade it |

## Trust boundaries and actors

1. **The user** is trusted, and makes every consequential choice: folders, restore, versioning, exports.
2. **Contents of monitored folders are untrusted.** File names, symlinks, repository configuration and cloud placeholders can be crafted by anyone who writes there: downloads, cloned repositories, other apps, AI agents.
3. **Other local processes running as the same user** are partly trusted. The sandbox stops them from reading FileGuard's container, but they can race FileGuard on files in shared folders.
4. **Other local users** are untrusted. They are kept out by POSIX permissions.
5. **The network** is out of scope: FileGuard makes no network connections and has no network entitlement.
6. **Git and cloud provider software** are external programs or extensions FileGuard interacts with. They are treated as untrusted input.

## Threats and mitigations

| # | Threat (category) | Mitigation | Evidence |
|---|---|---|---|
| T1 | Monitoring outside what the user authorised (Information disclosure) | Sandbox; folders only via the open panel plus bookmarks; `/` and FileGuard's own data folder refused; symlinks recorded, never followed | `addFolderValidation`, `SnapshotTests`, `--self-test` |
| T2 | Symlink in a monitored folder points elsewhere; a copy follows it (Disclosure) | Scanner and backup search never descend into links. Version capture opens sources with `O_NOFOLLOW_ANY` under a canonical root. Restore temp files are created `O_EXCL\|O_NOFOLLOW_ANY` and the mode is set with `fchmod` (Phase 9) | `versionCaptureRefusesAFileReachedThroughASymlinkedFolder`, `RecoveryIntegrationTests` |
| T3 | Restore path traversal or destination race (Tampering) | Name sanitised to one component; destination canonical, a directory (`lstat`) and writable; exclusive temp file; `renamex_np(RENAME_EXCL)` with "(restored N)" retries; SHA-256 verified before and after | `RecoveryTests`, `restoreNeverOverwrites`, race test |
| T4 | Hostile repository runs code via `git status` (Elevation inside the sandbox) | Only real Git binaries that other users can't modify; `.git` must be a real directory or file; no optional locks; fsmonitor off; every filter neutralised; odd filter names mean Git is not run; scrubbed environment; timeouts; pipe deadlines | `gitStatusIsReadOnlyAndRunsNoRepositoryPrograms`, `oddlyNamedFilterMeansGitIsNotRun` |
| T5 | Cloud placeholder downloaded by FileGuard (Disclosure / resources) | `SF_DATALESS` checked before any open; versioning skips placeholders; Git skipped when placeholders are present; diagnostics use metadata only | `CloudDiagnosticsTests`, `gitIsSkippedWhenTheRepositoryHasCloudPlaceholders` |
| T6 | Private paths leak through logs (Disclosure) | No paths in public logs; error text `.private` (Phase 9) | audit (docs/SECURITY_REVIEW.md) |
| T7 | Deleted history recoverable from disk (Disclosure) | Clear History deletes every history table, then `VACUUM` and a WAL `TRUNCATE` checkpoint; `secure_delete=FAST`; versions deleted with their folder tree; partial copies swept at launch | `clearHistoryLeavesNoPathsInTheDatabaseFiles`, `partialVersionCopiesAreCleanedUp` |
| T8 | Another local user reads history or versions (Disclosure) | Container plus 0700 folders, 0600 database (and WAL/SHM), objects and exports | `dataDirectoryIsCreatedOwnerOnly`, database permission test |
| T9 | SQL injection via file names (Tampering) | Bound parameters only; `LIKE` escaped; trigram input checked | audit: no value interpolation |
| T10 | Crafted database row escapes the Versions folder (Tampering) | Object paths accept only 64-hex SHA-256 values | `versionObjectPathsCannotEscape` |
| T11 | Lost or duplicated history after a crash, disk full or overload (Integrity, A5) | Persist before notify; checkpoint never ahead of stored events (in-flight guard); replay deduplicated by raw FSEvents ids; failing COMMIT rolls back cleanly; storage errors buffered, retried every 5 s and shown in the status; bad events can't block others; overflow becomes a visible gap | `afterACrash…`, `diskFull…`, `aFailedCommit…`, `aFailingEvent…` |
| T12 | Event flood exhausts CPU or memory, or hides changes (Denial of service) | Bounded FSEvents queue with rescan and a gap; incident windows O(1) per event; bounded version queue; retention in slices; benchmarks | `incidentDetectionOfALargeBurstIsFast`, benchmark |
| T13 | FileGuard misattributes or overstates (Repudiation / trust) | Confidence labels; no process attribution (ADR-0016); fixed wording in reports and incidents; no malware vocabulary | `reportNeverAttributesChangesToAnAgent`, incident wording tests |
| T14 | Quitting hangs or loses data (Availability) | Concurrent stop of folders; 8 s watchdog; events already persisted; a skipped checkpoint only means replay (deduplicated) | lifecycle review |
| T15 | Login item or background persistence without consent | `SMAppService.mainApp` only when the user toggles it; no helper or agent | Settings › General › Startup |

## Residual risks (accepted, documented)

- **Same-user processes.** A malicious process running as the user can modify monitored files, Git binaries in user-writable Homebrew paths, or the folder FileGuard restores into. FileGuard detects and records such changes, but cannot prevent them (out of scope for a sandboxed app).
- **Container data at rest.** The database and versions are not encrypted. They are protected by FileVault (if on), the sandbox container and POSIX permissions.
- **Git with the user's global configuration.** Git runs with the sandbox container as its home, so the user's own global Git configuration (`~/.gitconfig`) isn't applied, apart from the overrides FileGuard sets itself.
- **Ad-hoc signing.** The app is not notarized yet; that is Phase 10. Users must approve it on first launch.
- **Git helper processes.** A Git child that keeps running after a timeout is abandoned, not killed as a process group. It still runs inside the sandbox.

## Dependency and licence review

- **Third-party code: none.** The app uses only Apple frameworks: SwiftUI, AppKit, Foundation, CoreServices (FSEvents), CryptoKit, UserNotifications, ServiceManagement, Charts and OSLog, plus the system `libsqlite3` (public domain).
- **No package dependencies.** `Package.swift` has none; see ADR-0009.
- **External programs FileGuard can run:** the user's own Git (GPLv2), invoked as a separate process and never linked; `hdiutil` in tests only.
- **Licence obligations for distribution:** none beyond Apple's SDK terms. Choosing FileGuard's own licence is still open (PROJECT_STATE).
