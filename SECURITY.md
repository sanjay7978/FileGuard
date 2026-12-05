# Security policy

FileGuard is in early development and has no released versions yet.

## Reporting a vulnerability
Please **do not open a public issue** for security problems. Use GitHub's private vulnerability reporting ("Report a vulnerability" on the repository's Security tab). Include the steps to reproduce, the impact, and the macOS version.

## Design commitments
- Only folders explicitly chosen by the user are monitored. The app is sandboxed with the minimum entitlements.
- No network access, telemetry or uploads.
- File contents are never read for monitoring. Paths are treated as private data in logs.
- FileGuard never modifies or deletes user files, and it never overwrites when restoring.
