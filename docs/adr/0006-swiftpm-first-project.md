# ADR-0006: SwiftPM-first project; Xcode project deferred

- Status: Accepted (Phase 1)
- Date: 2026-12-05

## Context
Phase 1 asks for an Xcode project, but only the Command Line Tools (Swift 6.3.3) are installed. With the CLT we can compile SwiftUI/AppKit and run Swift Testing (XCTest is not available, and neither are UI tests). Separately, keeping logic in a library that the app shell imports is good architecture regardless of the tooling.

## Decision
- `Package.swift` at the repository root defines:
  - `FileGuardCore` (library): `FileGuard/Core`, `FileGuard/Services`, `FileGuard/Shared`. All domain logic, no SwiftUI.
  - `FileGuard` (executable): `FileGuard/App`, `FileGuard/Features`. The SwiftUI/AppKit shell.
  - `FileGuardTests` (unit) and `FileGuardIntegrationTests` (temp-folder filesystem tests), both using **Swift Testing**.
- `scripts/build-app.sh` assembles `build/FileGuard.app` (Info.plist + binary), signs it ad-hoc with the sandbox entitlements, and verifies the signature.
- `scripts/test.sh` adds the CLT's `Testing.framework` search paths only when Xcode is absent.

## Consequences
- The app builds, launches, runs sandboxed and is tested without Xcode.
- `FileGuardUITests` (XCUITest) **cannot exist yet**. UI is covered by `AppModel` tests plus manual checks.
- When Xcode is installed, either open `Package.swift` directly or create a thin `.xcodeproj` app target that depends on `FileGuardCore` (needed for asset catalogs, app icons, notarized archives and UI tests). Revisit in Phase 4 or 10.
- Resource handling (asset catalogs) is limited until then. SF Symbols cover the icons.
