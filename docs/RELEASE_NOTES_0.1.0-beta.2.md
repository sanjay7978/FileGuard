# FileGuard 0.1.0 beta 2

The second beta of FileGuard, a privacy-first file activity recorder for macOS 15+ on Apple silicon. It has the same features as [beta 1](https://github.com/sanjay7978/FileGuard/blob/main/docs/RELEASE_NOTES_0.1.0-beta.1.md), and uses noticeably less memory and CPU with large folders.

> **This build is not notarized.** It is signed ad-hoc. On first launch, open **System Settings › Privacy & Security** and click **Open Anyway** ([install guide](https://github.com/sanjay7978/FileGuard/blob/main/docs/INSTALL.md)). Check the download against `SHA256SUMS` first. Updating from beta 1 keeps your history and settings.

## What's new

**Lower memory and CPU for large folders.** Measured on a MacBook Air M3 with the in-sandbox benchmark, window closed, editing one file per second:

| | beta 1 | beta 2 |
|---|---|---|
| 100,000 files: memory | 175 MB | **113 MB** |
| 100,000 files: CPU | 4.9 % | **1.9 %** |
| 100,000 files: first scan | 2.8 s | **0.95 s** |
| 20,000 files: memory | 85 MB | **74 MB** |
| 20,000 files: CPU | 2.6 % | **1.8 %** |

**How:**
- The list of watched files is stored more compactly (843 → 489 bytes per file).
- Batches of changes no longer copy that whole list.
- Free memory is returned to macOS after big scans and bursts of changes.

Details: [PERFORMANCE.md](https://github.com/sanjay7978/FileGuard/blob/main/docs/PERFORMANCE.md).

## Known limitations

- Memory is still above 100 MB at around 100,000 files (113 MB) and while the main window is open (about +50 MB). It peaks briefly during very large bursts before dropping back.
- Everything else listed for [beta 1](https://github.com/sanjay7978/FileGuard/blob/main/docs/RELEASE_NOTES_0.1.0-beta.1.md) still applies:
  - FileGuard can't tell which app changed a file, or where a file went after it left a monitored folder.
  - It is not notarized and runs on Apple silicon only.
  - It hasn't been tested yet by outside beta testers.

## License

MIT — see [LICENSE](https://github.com/sanjay7978/FileGuard/blob/main/LICENSE).

## Feedback

Use the beta issue templates on GitHub. Report security issues privately ([SECURITY.md](https://github.com/sanjay7978/FileGuard/blob/main/SECURITY.md)).
