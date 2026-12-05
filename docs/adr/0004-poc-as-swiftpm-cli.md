# ADR-0004: Phase 0 PoC as a standalone SwiftPM command-line tool

- Status: Accepted (Phase 0)
- Date: 2026-12-05

## Context
Full Xcode is not installed (only the Command Line Tools with Swift 6.3.3). The spec asks for a minimal CLI proof of concept.

## Decision
Build `poc/fsevents-poc` as a SwiftPM executable (Swift 6 language mode, macOS 15 target), kept separate from the future app. It is disposable: Phase 2 re-implements the ideas with persistence and tests, and the code is not imported into the app.

## Consequences
The PoC can be built and run with `swift build`. The real app (Phase 1) requires installing Xcode.
