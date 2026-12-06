# ADR-0015: Developer sessions, read-only Git comparison and metadata-only cloud diagnostics

- Status: Accepted (Phase 8)
- Date: 2026-12-06

## Context
Developers want to see what changed in a project while a build, a refactor or an AI coding agent ran.
- FileGuard already stores every observed change with evidence and confidence. What is missing is a named window, a net per-file summary, and a comparison with what Git sees.
- Cloud-synced folders add states FileGuard should explain without downloading anything: placeholders, a local copy removed, a folder that disappears.
- FileGuard has no process-level evidence (see ADR-0016), so none of this can say *who* made a change.

## Decision

### 1. Sessions are time windows over stored events
`DeveloperSessionService` records a name, the chosen folders and the start and end times.
- The report (`SessionReportBuilder`, pure) reads stored `file_events` for those folders in `[start, end]`. It never re-tags events, so `file_events.session_id` stays unused.
- Only one session runs at a time. A running session survives app restarts (it is a database row), and monitoring gaps that overlap it are listed in the report.
- "Stop" waits 1.5 s so changes made just before it are delivered (FSEvents latency plus normalisation).
- **Net per-file outcomes:** events are grouped by item, following `previousPath → path` across renames and moves. A new item at a path whose item was removed counts as a different item. Each group becomes one of:
  - created
  - modified
  - moved or renamed (and edited, if the contents changed)
  - removed
  - temporary (created and removed)
  - attributes only
  - cloud state

  Files and folders are counted separately.
- Every report carries fixed statements:
  - it lists only observed changes;
  - times are observation times;
  - changes are **not attributed** to any app, tool or agent.

  Monitoring gaps and truncation (over 50,000 events) are disclosed.
- **Export:** Markdown or JSON, to a place the user picks in a save panel. It contains paths and metadata only, never file contents.

### 2. Optional, read-only Git comparison
The user opts in per session. FileGuard looks for repositories in the folder itself or one level below it, by the presence of `.git`; it never follows symlinks.
- **Git binary:** only real installations are used: Command Line Tools, Xcode, or Homebrew.
  - `/usr/bin/git` is excluded. The `xcrun` shim refuses to run inside the App Sandbox (verified: "xcrun: error: cannot be used within an App Sandbox") and could trigger an install prompt.
  - With no Git installed, the option is disabled and labelled.
- **Commands run:** only `status --porcelain=v2 -z --branch --untracked-files=all --ignore-submodules=all`, `config --get-regexp` and `rev-list --count` (with validated object IDs). All are read-only.
- **Hardening against repository-configured code and writes:**
  - `--no-optional-locks` and `GIT_OPTIONAL_LOCKS=0`: the index is not refreshed or written.
  - `core.fsmonitor=false`: no hook runs.
  - Every configured `filter.<name>.clean/process/smudge` is overridden with an empty command and `required=false`: no filter program runs.
  - Also: `core.untrackedCache=false`, `GIT_CONFIG_NOSYSTEM`, `GIT_ATTR_NOSYSTEM`, `GIT_TERMINAL_PROMPT=0`, `GIT_CEILING_DIRECTORIES`, a minimal `PATH`, stdin from `/dev/null`, a 20 s timeout and a 16 MiB output cap.
  - **Verified:** a hostile test repository (filter + fsmonitor configured, stale index) runs both programs with plain `git status`, runs neither with FileGuard's call, and leaves every file under `.git` byte-for-byte and mtime identical.
- **Cloud placeholders:** if the monitor's snapshot shows any placeholder inside the repository, Git is not run and the reason is shown, because Git could download those files while comparing contents.
- **Report:**
  - Git status at start versus stop gives: newly changed, already changed at start, no longer changed, and HEAD/branch changes with a commit count.
  - Cross-referenced with observed events: Git's state for each observed file, and "untracked files changed during the session".
  - "Reported by Git but not observed" lists files changed before monitoring, during a gap, or only in the index.
  - A change that existed before the session is never presented as a session change.
- **Sandbox:** Git runs as a child of the sandboxed app and inherits its sandbox. The `--self-test` verifies it inside the signed app bundle.

### 3. Cloud diagnostics (metadata only)
- **Provider:**
  - identified from the folder's location: iCloud Drive in `~/Library/Mobile Documents`; File Provider folders in `~/Library/CloudStorage/<Vendor>-<account>`, where only the vendor is shown and the account part never is;
  - or from what macOS reports: `isUbiquitousItem`, and the volume keys for network or removable volumes.
- **Folder facts:** placeholder counts and sizes come from the stored snapshot (`SF_DATALESS`), so no disk access is needed.
- **File facts:** come from URL resource values (downloading status, uploaded, uploading, conflicts, excluded from sync). Nothing is opened, hashed or downloaded.
- **New event kinds** (`content-evicted`, `content-downloaded`): when `SF_DATALESS` flips on the same identity with the same size and modification time, the normalizer records that the local copy was removed (the file stays in the folder) or that it was downloaded. This is the evidence that separates "local copy removed" from a removal. These kinds never feed removal, modification or rename incident rules.
- **Statement labels:** every statement is labelled *Confirmed* (fact read from macOS or the file system), *Likely* (inference) or *Unknown*. For example, a cloud folder becoming unavailable is "likely the provider was quit or signed out — not necessarily deleted"; whether the provider finished syncing is Unknown.

### 4. Entitlements
No new entitlement. Running a child process needs none, and Git reads only folders the user already granted.

## Consequences
- Sessions cost nothing while idle: they are rows plus queries.
- Git comparison depends on a user-installed Git. A repository's global ignore file is not visible inside the sandbox (its home directory is the container), so files ignored only globally may show as untracked.
- Not yet verified on a real user-selected folder: whether the Git child process inherits access to a security-scoped folder. Inheritance is expected, and verified for the container. If it fails, the report shows Git's own error as "Not available" rather than a result.
- Provider upload state depends on what each provider reports to macOS. Missing values are shown as Unknown.
