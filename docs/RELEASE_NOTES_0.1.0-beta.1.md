# FileGuard 0.1.0 beta 1

The first beta of FileGuard, a privacy-first file activity recorder for macOS 15+ on Apple silicon.

> **This build is not notarized.** It is signed ad-hoc. On first launch, open **System Settings › Privacy & Security** and click **Open Anyway** ([install guide](https://github.com/sanjay7978/FileGuard/blob/main/docs/INSTALL.md)). Check the download against `SHA256SUMS` first.

## What's in it

- **History you can search.** Every change in the folders you choose is recorded and kept across restarts. You can find a file by any name it ever had.
- **Investigation.** A file's story, with evidence for every step. Each conclusion is labelled observed, inferred or unknown, and monitoring gaps are shown.
- **Explained alerts.** Bulk removal, mass edits or renames, changes in important locations, unusual activity, and folders that become unavailable. Alerts are grouped and rate-limited, and never use alarmist language.
- **Safe recovery.** Restore from FileGuard's own versions (opt-in per folder, quota-limited) or from a backup folder you choose. Restores are verified by SHA-256 and never overwrite. You also get Trash and Time Machine guidance.
- **Developer sessions.** Named sessions with a report of every file created, changed, moved or removed, an optional read-only Git comparison, and Markdown or JSON export. Changes are never attributed to an app or agent.
- **Cloud diagnostics.** Placeholders versus local copies, and "local copy removed" versus "removed", each marked Confirmed, Likely or Unknown. Nothing is downloaded.
- **Control.** Pause or resume monitoring, ignored-item rules, history limits and clearing, optional open at login, and demo mode.

## Privacy and security

- Sandboxed. The only entitlements are user-selected folders and bookmarks. No network, no Full Disk Access, no helpers.
- File contents are read only for opt-in versions and the optional Git comparison. Nothing ever leaves the Mac.
- Security review and threat model: [SECURITY_REVIEW.md](https://github.com/sanjay7978/FileGuard/blob/main/docs/SECURITY_REVIEW.md), [THREAT_MODEL.md](https://github.com/sanjay7978/FileGuard/blob/main/docs/THREAT_MODEL.md).

## Performance (MacBook Air M3)

- 0.08 % CPU when idle.
- 74–85 MB in the menu bar while watching 20,000 files.
- Searches over 100,000 events take a few milliseconds.

Details: [PERFORMANCE.md](https://github.com/sanjay7978/FileGuard/blob/main/docs/PERFORMANCE.md).

## Known limitations

- FileGuard can't tell which app changed a file, or where a file went after it left a monitored folder.
- Versions contain content only from after changes FileGuard observed.
- Memory exceeds 100 MB for very large folders (over about 50,000 items) or while the main window is open.
- Real sleep/wake and long multi-day runs have not been tested yet. That is what this beta is for.
- Not notarized. Apple silicon only.

## License

MIT — see [LICENSE](https://github.com/sanjay7978/FileGuard/blob/main/LICENSE).

## Feedback

Use the beta issue templates on GitHub. Report security issues privately ([SECURITY.md](https://github.com/sanjay7978/FileGuard/blob/main/SECURITY.md)).
