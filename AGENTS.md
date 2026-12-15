# AGENTS.md — FileGuard instructions for coding agents

FileGuard: privacy-first native macOS file activity monitor ("black box recorder for files").
Full requirements: [docs/MASTER_SPEC.md](docs/MASTER_SPEC.md) (source of truth — read the relevant section, not the whole file, unless starting a new phase).

## Session start (mandatory)
1. Read this file and [PROJECT_STATE.md](PROJECT_STATE.md).
2. Read only the MASTER_SPEC section for the current phase (§9 Phase N), plus §10–§12 when testing/reporting.
3. Inspect relevant source files before changing anything.
4. Never rely on chat history or agent memory alone; the repo is the record.

## Phase gate
- Work on ONE phase at a time. Current phase is in PROJECT_STATE.md.
- Do not start the next phase without the user's explicit approval.
- Do not start any work until the user says to begin.
- Workflow per phase: spec §11 (14 steps). Completion report: spec §12.

## Stack
Swift + SwiftUI (AppKit where needed), FSEvents, SQLite via GRDB.swift (pending dependency review), Swift Concurrency, CryptoKit, UserNotifications, OSLog, XCTest/Swift Testing. Target macOS 15+, Apple Silicon (MacBook Air M3). No Electron, no web core, no external AI APIs, fully offline.

## Architecture boundaries
Logical modules (spec §6): FileMonitoringEngine, SnapshotEngine, EventNormalizationEngine, FileIdentityEngine, DatabaseLayer, HistoryEngine, SearchEngine, IncidentDetectionEngine, InvestigationEngine, RecoveryEngine, DeveloperSessionEngine, CloudDiagnostics, PermissionManager, NotificationManager, SettingsManager, DiagnosticsManager, NativeUserInterface.
Start simple; split into packages/targets only with a clear testing/architecture benefit. Repo layout: spec §7. Document departures in docs/adr/.

## Security & safety rules (never)
- Monitor anything not explicitly authorized; touch Desktop/Documents/Downloads/real repos/personal data in tests.
- Write inside monitored folders; modify or delete user files; overwrite on restore by default.
- Disable SIP/Gatekeeper, bypass TCC, run `sudo`, install background services — without explicit approval.
- Commit secrets, upload private data, push to a remote, reset unrelated changes.
- Log private file paths unnecessarily; follow symlinks out of scope.
- Claim guaranteed capture/recovery, label activity as malware without evidence, or attribute changes to a process/AI agent without verified evidence.
- Always distinguish observed facts / inferred events (with confidence) / uncertainty / monitoring gaps.

## Coding conventions
- Logic goes in `FileGuardCore`; `FileGuard/App` + `Features` stay thin. Services are chosen only in `AppEnvironment`.
- Concurrency rules: docs/ARCHITECTURE.md → "Concurrency conventions".
- Paths: always `canonicalPath()` (realpath). Never `URL.resolvingSymlinksInPath()` for anything compared with FSEvents paths.
- Monitoring claims must stay within docs/MONITORING_ACCURACY.md.
- Database: bound parameters only (never interpolate values into SQL); schema changes = a NEW migration appended to `Schema.migrations` (never edit a shipped one) + a migration test; persist before notify; keep DB files 0600. See docs/DATABASE.md.
- No third-party dependencies without an ADR (ADR-0009).
- UI (ADR-0011): no `.fixedSize(horizontal: false, vertical: true)` on text outside a scroll view (it breaks the window's minimum size); uniform row heights in live-updating `Table`/`List`; queries only in the database actor, debounced via `dataVersion`; demo data always labelled; unbuilt screens stay in "Coming Later" with their phase; verify a file exists before Reveal in Finder.
- Investigation (ADR-0012): every step/finding cites evidence; no step without a stored event (own or parent folder); related files are candidates, never merged; only verified paths are revealable.
- Developer sessions (ADR-0015): reports come only from stored events; never attribute a change to an app, tool or agent (no process evidence, ADR-0016); Git runs only through `GitInspector` (read-only, hardened, never `/usr/bin/git`, skipped with cloud placeholders); cloud diagnostics are metadata-only and label statements fact / inference / unknown; never download a cloud file.
- Reliability (Phase 9, docs/SECURITY_REVIEW.md):
  - never save a checkpoint while emitted events are unpersisted;
  - feed only newly stored events (`storeNew`) to the UI, incidents and versions;
  - mutate dictionary values by take-out/put-back in hot paths (`dict[k]!.mutate()` copies in debug builds);
  - copy files with `O_NOFOLLOW_ANY` (never combined with `O_NOFOLLOW`: EINVAL);
  - when mutating a stored struct that owns the snapshot (e.g. `FolderMonitor.normalizer`), take it out first (`var n = normalizer; normalizer = nil; …; normalizer = n`, with no await or return in between), or every batch copies the whole snapshot;
  - coalesce UI updates; new performance claims must come from `--benchmark` runs.
- Release (Phase 10, docs/RELEASE.md): release binaries must contain no local build paths (built with `-gnone`, `-oso_prefix`, `strip -S`; checked by verify-release.sh); never claim Developer ID signing, notarization, App Store or public release unless it actually happened.
- Recovery (ADR-0014): never overwrite (exclusive rename, "(restored N)" names); restore only after user approval to a user-chosen destination; verify by SHA-256 and record every outcome; versioning off until the user opts in per folder; never copy sensitive patterns or dataless files; never claim guaranteed recovery.
- Incidents (ADR-0013): explain counts, span, threshold and benign causes; never use malware/ransomware/virus/attack wording; never act on files, apps or processes; alerts obey NotificationPolicy.
- UI check: `open -n build/FileGuard.app --args --demo --appearance light|dark`.
- Swift API Design Guidelines; small types; value types for models; `actor` for shared mutable state.
- No blocking work on the main thread; bounded queues + backpressure for event ingestion.
- Nullable fields when data is genuinely unknown — never invent values.
- Errors are typed and surfaced; no silent data loss.
- Mock/demo data must be visibly marked.

## Build & test commands
App (SwiftPM, see ADR-0006; works with Command Line Tools only):
- Build: `scripts/build.sh [debug|release]`
- Test (unit + integration, Swift Testing): `scripts/test.sh` (extra args go to `swift test`, e.g. `--filter AppModel`)
- Bundle signed sandboxed app: `scripts/build-app.sh` → `build/FileGuard.app`
- Run: `scripts/run.sh` (live) or `scripts/run.sh --demo` (simulated, clearly labelled data)
- In-sandbox check (FSEvents + bookmarks inside the sandbox): `build/FileGuard.app/Contents/MacOS/FileGuard --self-test`
- In-sandbox benchmark (disposable container data, never the real DB): `caffeinate -i -s open -n -W --stdout out.json build/FileGuard.app --args --benchmark --files 20000 --idle-seconds 600 --burst 10000` (see docs/PERFORMANCE.md; a run with a system sleep reports itself INVALID)
- Release candidate (local only, never uploads): `scripts/release.sh beta.N` → build/dist (ZIP, DMG, SHA256SUMS, BUILD_INFO), then `scripts/verify-release.sh`. Publishing commands in docs/RELEASE.md run ONLY with the owner's explicit approval.
- Screenshots (demo data): `open -n -W build/FileGuard.app --args --capture-screenshots /x --appearance light|dark` → written inside the app container's tmp/FileGuard-screenshots (sandbox).
- App icon: `swift scripts/make-icon.swift` (reproducible; writes FileGuard/Resources/AppIcon.icns).
- Manual-test fixtures: `scripts/create-test-workspace.sh [path] [--reset]` (default `~/FileGuardTestWorkspace`)
- Logs: `log stream --predicate 'subsystem == "io.github.sanjay7978.fileguard"' --level debug`
- Phase 0 PoC build: `cd poc/fsevents-poc && swift build -c release`
- Phase 0 PoC tests: `./.build/release/fgpoc scenarios --report ../results/scenario-results.md` (expects 27 pass, 1 info)
- PoC manual watch: `./.build/release/fgpoc watch <disposable-folder> [--raw]`

## Testing rules (spec §10)
- Disposable temp dirs + synthetic files only.
- Separate deterministic unit tests from async filesystem integration tests; bounded timeouts.
- Never weaken assertions, hide failures, or claim unexecuted tests passed.

## Git conventions
- Commits and PRs use the repository owner's identity only. **Do not add `Co-Authored-By: Claude` trailers or "Generated with Claude Code" lines** (owner's explicit instruction).
- Never push or force-push without the owner's approval.

## Definition of done
Builds; relevant tests executed and passing (results recorded); security/correctness reviewed; PROJECT_STATE.md and affected docs updated; phase acceptance criteria (spec §9) met — otherwise mark partial/blocked.

## Token budget for agents
- Read files with offset/limit; grep before reading.
- Delegate routine implementation/log-heavy runs to cheaper subagents where available.
- Keep PROJECT_STATE.md current so new sessions don't need chat history.
