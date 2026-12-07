# Security policy

FileGuard is in beta. Security fixes are made on `main` and in the latest beta release.

| Version | Supported |
|---|---|
| 0.1.x beta (latest) | ✅ |
| Older betas / development builds | ❌ — please update |

## Reporting a vulnerability
Please **do not open a public issue** for security problems. Use GitHub's private vulnerability reporting ("Report a vulnerability" on the repository's Security tab). Include the steps to reproduce, the impact, the FileGuard version (FileGuard › About) and the macOS version. Never include your own private files or paths in a report — a minimal synthetic reproduction is best.

What to expect: an acknowledgement within 7 days, an assessment and planned fix within 30 days for confirmed issues, and credit in the changelog if you want it. Please allow a fix to be released before public disclosure.

In scope: anything that lets FileGuard read, copy, change or reveal data outside what the user authorised; restore overwriting or escaping its destination; unsafe handling of repository configuration (Git comparison); privacy leaks (logs, exports, files left on disk); crashes or data loss triggered by file names or folder contents. The design and its known residual risks are in [docs/THREAT_MODEL.md](docs/THREAT_MODEL.md).

## Design commitments
- Only folders explicitly chosen by the user are monitored. The app is sandboxed with the minimum entitlements.
- No network access, telemetry or uploads.
- File contents are never read for monitoring. Paths are treated as private data in logs.
- FileGuard never modifies or deletes user files, and it never overwrites when restoring.
