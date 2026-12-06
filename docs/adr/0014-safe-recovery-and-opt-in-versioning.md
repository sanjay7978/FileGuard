# ADR-0014: Safe recovery assistance and opt-in, quota-limited versioning

- Status: Accepted (Phase 7)
- Date: 2026-12-06

## Context
When a file disappears or is overwritten, users want it back. FileGuard records metadata only and sees changes *after* they happen (FSEvents), it cannot read the Trash or Time Machine through supported APIs inside the sandbox, and a careless restore can itself destroy data (overwriting a newer file with an older one). Recovery must therefore be honest about what is possible, approved by the user, and incapable of overwriting.

## Decision
1. **Availability model** (`RecoveryAvailability`), in priority order:
   - `existingElsewhere`: the file, or its continuation in another monitored folder, exists at a location verified on disk *now*. This is shown as "Open in Finder", not as a restore.
   - `fileguardVersion`: FileGuard holds stored copies (only if versioning was on for that folder).
   - `possiblyInTrash`: it left the folder (how Move to Trash looks). This is inferred with low confidence and guided only; FileGuard never reads the Trash.
   - `backupCopy`: a file found in a backup folder the user chose (via the open panel). Matches are ranked same relative path, then same name and size, then same name. The search never follows symlinks.
   - `unknown` / `noKnownCopy`: stated plainly, with a Time Machine guide. FileGuard uses no private Time Machine interfaces.
2. **Restore flow:** preview → user picks the destination folder (open panel) and name → plan → user presses Restore.
   - `RecoveryEngine.plan` sanitizes the name (no separators, `.`/`..` or control characters; ≤240 bytes).
   - If the name is taken, the plan proposes `Name (restored).ext`, then `(restored 2)` and so on. The original is never replaced, and this is shown before confirming.
   - `restore`:
     1. Streams the source into `.fileguard-restore-<uuid>` inside the destination, created with `O_CREAT|O_EXCL|O_NOFOLLOW` and mode 0600, hashing as it copies (SHA-256).
     2. Compares the hash with the expected one and deletes the temporary file on a mismatch.
     3. Moves the file into place with `renamex_np(RENAME_EXCL)`, which fails instead of replacing if a file appeared meanwhile; it then retries with the next free name.
     4. Re-hashes the final file.
   - Every outcome, success or failure, is recorded in `recovery_records` with the checksum and a verified flag.
   - The source (stored copy or backup file) is only read.
3. **Opt-in versioning** (`VersionStore`):
   - Off for every folder until the user turns it on per folder and confirms an alert that explains content copying.
   - After stored live events (created, modified, replaced, moved in), FileGuard copies the file's content into `<data>/Versions/objects/<sha[0..2]>/<sha>` (0600, folder 0700). Content-addressed storage deduplicates, and identical consecutive content is skipped.
   - It skips:
     - sensitive patterns, by default `.env*`, keys, certificates, keychains, password databases, `credentials*` and `.netrc`; users can edit the list, with name globs or folder/path globs;
     - non-regular files;
     - dataless cloud placeholders (never downloaded);
     - files over the size limit (100 MB by default);
     - files that changed while being copied (comparing stat before and after: identity, size, mtime).
   - Capture runs on a background queue, de-duplicated per path, so it never blocks the monitor.
   - Retention (30 days by default) and the quota (2 GiB by default, oldest removed first) are enforced after settings changes and every 50 captures. Objects with no references are deleted from disk.
   - "Delete All Versions" removes only FileGuard's own copies.
4. **Entitlement:** `files.user-selected.read-only` became `files.user-selected.read-write`.
   - Write access exists only for folders the user picks in an open panel, which is what lets a restore write to the chosen destination.
   - Monitoring code still never writes inside monitored folders. Restores write only to the destination the user explicitly picked for that restore, which may be inside a monitored folder if the user chooses so.

## Honest coverage statement (shown in the app)
FileGuard captures the content a file has *after* each change it observes. It cannot provide content from before it first saw the file, rapid successive saves may coalesce into one copy, and skipped files (above) have no copies. Recovery availability is never guaranteed.

## Consequences
- Versioning uses disk space. It is bounded by quota and retention and shown in Settings › Versions.
- Copies are plaintext inside the user-only, sandboxed data folder. Encryption at rest is deferred to Phase 9's security review.
- Trash and Time Machine remain guided. A future helper could offer more, but it would need a new ADR.
- Schema v3: `version_objects`, `file_versions`, and `sha256` + `verified` columns on `recovery_records`.
