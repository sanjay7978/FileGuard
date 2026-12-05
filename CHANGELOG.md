# Changelog

All notable changes to this project are documented here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org) once releases begin.

## [Unreleased]
### Added
- Phase 2: FSEvents monitoring engine. Per-folder actor with bounded ingestion and overflow recovery, indexed snapshots, normalizer with identity correlation and confidence labels, monitoring gaps, per-stream checkpoints with volume-database validation and verification rescans, pause/resume, unavailable-folder retry, exclusion rules, safe shutdown. Folder add/remove UI, gaps in the dashboard, read-only user-selected and bookmark entitlements, `--self-test`. 99 tests.
- Phase 1: native SwiftUI app shell (window, menu bar item, settings), `FileGuardCore` module (domain models, typed errors, OSLog logging, configuration, settings, folder-access bookmarks, monitoring and history service boundaries, demo/mock services), Swift Testing unit and integration targets, build/test/run/workspace scripts, sandboxed ad-hoc signed `.app` bundling.
- Phase 0: research, feasibility and architecture docs; ADRs 0001–0005; FSEvents proof of concept (`poc/fsevents-poc`).

### Fixed
- Paths are canonicalized with realpath(3): `URL.resolvingSymlinksInPath()` stripped `/private`, so events were discarded as out of scope (found in Phase 2 integration tests).
