# ADR-0003: Sandboxed, least-privilege app with user-selected folders (provisional)

- Status: **Proposed**. Needs a Phase 1/2 spike to confirm that FSEvents works with security-scoped bookmarks in the sandbox.
- Date: 2026-12-05

## Context
FileGuard reads metadata of folders the user cares about. Broader options (Full Disk Access, root helpers, Endpoint Security) increase risk and user friction, and they contradict the privacy-first principle.

## Decision
- Enable App Sandbox with `com.apple.security.files.user-selected.read-only` and `com.apple.security.files.bookmarks.app-scope`.
- No Full Disk Access, no privileged helper, no launch daemon.
- Distribute outside the Mac App Store first (Developer ID + notarization, investigated in Phase 10). Keep sandbox compatibility so the App Store stays possible.
- If the spike shows FSEvents cannot work under these entitlements, revisit this ADR with the user before proceeding.

## Consequences
Users must pick each folder, and FileGuard cannot read `~/.Trash` or Time Machine directly, so it provides guided recovery instead.
