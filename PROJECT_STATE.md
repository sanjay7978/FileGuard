# PROJECT_STATE.md

_Last updated: 2026-12-05_

## Current phase
**Phase 1 — Project foundation: COMPLETE (with one documented deviation), awaiting the user's review and explicit approval.**
Do NOT start Phase 2 until the user approves.

Public repo: https://github.com/sanjay7978/FileGuard. Phase 0 was pushed as the initial commit. Phase 1 was committed and pushed on 2026-12-05.

## Completed
### Phase 0 (approved by proceeding)
Research docs, competitor analysis, feasibility, PRD, validation plan, ADRs 0001–0005, and the FSEvents PoC (`poc/fsevents-poc`: 27 pass / 1 info).

### Phase 1
- SwiftPM project (ADR-0006): `FileGuardCore` library, `FileGuard` SwiftUI app, `FileGuardTests`, `FileGuardIntegrationTests` (Swift Testing).
- Domain models, typed errors, OSLog categories (paths are private), `AppConfiguration` (data dir 0700, with checks that the data dir is never monitored).
- Service boundaries: `FileMonitoringService` (+ `InactiveMonitoringService`), `HistoryStore` (+ bounded `InMemoryHistoryStore`), `FolderAccessManager` (security-scoped bookmarks), `SettingsStore`.
- Mocks: `MockMonitoringService`. All events are `origin: .demo`, and the UI shows a demo banner and DEMO badges.
- Composition root `AppEnvironment` (`--demo` switches to mocks). `Broadcast<T>` gives bounded multi-subscriber streams.
- UI: main window (status header, recent events with confidence badges, empty/error states), menu bar extra (status, activity count, open dashboard, pause/resume, disabled "Find a File…", Settings, Quit), Settings (retention, menu bar count, clear history with confirmation, data location, mode).
- Scripts: `build.sh`, `test.sh`, `build-app.sh` (ad-hoc signed, sandboxed `.app`), `run.sh`, `create-test-workspace.sh` (marker-protected, refuses home/Desktop/Documents/Downloads).
- Docs: ARCHITECTURE (as-built section and concurrency conventions), ADR-0006, TEST_PLAN, AGENTS commands, README, CHANGELOG, SECURITY, CONTRIBUTING.

## Deviations from spec (documented)
- **No `.xcodeproj` and no `FileGuardUITests`**: Xcode is not installed (ADR-0006). The app builds, signs and runs via SwiftPM + scripts.

## In progress
- None.

## Pending (next phase, needs approval)
- Phase 2 — file monitoring engine. First task: a spike confirming FSEvents works on a folder chosen in `NSOpenPanel` under the sandbox with `user-selected.read-only` + `bookmarks.app-scope` (risk R7). Then port the PoC normalizer into `FileGuardCore` with table-driven unit tests.

## Important design decisions
ADR-0001…0005 (Phase 0), plus ADR-0006 (SwiftPM-first; Xcode project deferred).

## Known bugs / tech debt
- `FileGuardApp.init` starts monitoring with an unstructured `Task`. Acceptable for now; revisit when real monitoring has a startup failure path.
- The menu bar "Find a File…" item is a disabled placeholder until search exists (Phase 4/5).
- The menu bar status item could not be verified by automation (Accessibility scripting is blocked for this shell, and the screen was a full-screen Space). The process, window and menus were verified. **The user must confirm the shield icon visually.**
- PoC tech debt (not carried into the app): see the Phase 0 notes in docs/TECHNICAL_FEASIBILITY.md.

## Open questions for the user
- Which products did "Chronos" and "Retrace" refer to?
- Install Xcode? It's needed before Phase 4/10 for the `.xcodeproj`, UI tests, asset catalog/app icon, and notarized archives. Not needed for Phase 2.
- License choice (needed before any release).

## Next exact step
Wait for the user's approval of Phase 1. Then: Phase 2 sandbox + bookmark + FSEvents spike.

## Last verified build/test results (2026-12-05, MacBook Air M3, macOS 27.2.1, Swift 6.3.3, CLT only)
- `swift build -c release` (clean): **0 warnings, 0 errors**.
- `scripts/test.sh`: **41 tests in 10 suites passed** (0.13 s).
- `scripts/build-app.sh`: `build/FileGuard.app` (696 KB), ad-hoc signed, hardened runtime, entitlement `app-sandbox` only; `codesign --verify --strict` OK.
- Launch: live and `--demo` both start. The sandbox container data dir is created as `drwx------`. Demo mode after ~12 s: ~100 MB RSS (SwiftUI app baseline, not yet optimized), 0.0 % CPU between demo events.
- Phase 0 PoC unchanged: 27 pass / 1 info.
