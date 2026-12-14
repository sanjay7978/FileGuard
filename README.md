<div align="center">

<img src="docs/screenshots/app-icon.png" width="128" alt="FileGuard icon"/>

# FileGuard

### A privacy-first black box recorder for your files on macOS

*What happened to my file? Where did it go? Can I get it back?*

![Platform](https://img.shields.io/badge/platform-macOS%2015%2B%20·%20Apple%20silicon-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![Status](https://img.shields.io/badge/status-beta%20(0.1.0)-orange)
![Privacy](https://img.shields.io/badge/privacy-100%25%20local-34C759)
![Network](https://img.shields.io/badge/network-none-lightgrey)
![Dependencies](https://img.shields.io/badge/dependencies-none-blue)
![License](https://img.shields.io/badge/license-MIT-green)

</div>

---

FileGuard watches **only the folders you choose**. It records what happens to the files in them (created, renamed, moved, changed, removed) and rebuilds each file's story, even across renames and moves. It explains bursts of unusual activity, helps you get files back without overwriting anything, and is **explicit about what it can't know**.

> **Beta.** FileGuard 0.1 is feature-complete for its first release and has been through a security, reliability and performance review. It hasn't yet been through an external beta, and the build is **not notarized** (see [Install](#install)). Please report problems via [GitHub Issues](../../issues).

## Screenshots

<p align="center">
  <img src="docs/screenshots/dashboard-dark.jpg" width="49%" alt="Dashboard (dark)"/>
  <img src="docs/screenshots/dashboard-light.jpg" width="49%" alt="Dashboard (light)"/>
  <img src="docs/screenshots/search-dark.jpg" width="49%" alt="Find a file by a name it used to have"/>
  <img src="docs/screenshots/file-details-dark.jpg" width="49%" alt="A file's evidence-based history"/>
  <img src="docs/screenshots/incidents-dark.jpg" width="49%" alt="An explained incident"/>
  <img src="docs/screenshots/developer-session-light.png" width="49%" alt="A developer session report"/>
</p>
<p align="center"><sub>Shown in demo mode: every item is simulated and labelled <b>DEMO</b>.</sub></p>

## What it does

| You ask… | FileGuard shows… |
|---|---|
| "Where is `Assignment.pdf`?" | It was *renamed to `DBMS_Assignment.pdf`, then moved to `Documents/College`*, and it is verified to be there now. Search works by any name the file ever had. |
| "Was this deleted?" | *It left the monitored folder at 09:12.* Whether it went to the Trash or somewhere else is labelled as unknown, never guessed. |
| "Is this normal?" | An explained incident such as *1,240 files removed from `Photos` in 40 s*, with the threshold, the time span, likely ordinary causes, and one alert rather than a flood. |
| "Can I get it back?" | Recovery options: where a copy still exists, FileGuard's own versions (if you turned them on), a backup folder you choose, or Time Machine guidance. Restores are **verified by SHA-256 and never overwrite**. |
| "What did that build or AI agent change?" | A named developer session reports every file created, changed, moved or removed, with an optional **read-only** Git comparison and Markdown or JSON export. It never says *who* made a change, because macOS doesn't provide that evidence. |
| "Is my cloud folder OK?" | Cloud diagnostics show placeholders versus local copies, and "local copy removed" versus "removed". Each statement is marked *Confirmed*, *Likely* or *Unknown*, and nothing is downloaded. |

### Principles

- **Local only.** No accounts, telemetry or network access (the sandbox grants none). History stays in the app's own container.
- **Least privilege.** Only folders you pick in the standard Open panel. No Full Disk Access, no helper, no background service.
- **Honest.** Every event is labelled *observed*, *inferred* or *unknown*, and monitoring gaps are always shown. FileGuard never claims guaranteed recovery and never uses "malware" language.
- **Non-destructive.** It never modifies, moves or deletes your files, and restores never overwrite.
- **Light.** Event-driven (FSEvents) with no polling: **0.08 % CPU** when idle, and **74–85 MB** in the menu bar while watching 20,000 files ([measurements](docs/PERFORMANCE.md)).

FileGuard is **not** an antivirus and **not** a backup tool. Keep using Time Machine.

## Install

**Requirements:** macOS 15 or later on Apple silicon.

1. Download the `.dmg` (or `.zip`) and `SHA256SUMS` from the [latest release](https://github.com/sanjay7978/FileGuard/releases) (currently **0.1.0 beta 1**, a pre-release). Check the download with `shasum -a 256 -c SHA256SUMS`.
2. Drag **FileGuard** to **Applications**.
3. The beta is **not notarized**, so the first time you open it, macOS blocks it. Go to **System Settings › Privacy & Security › Open Anyway**.

The full guide (first run, demo mode, updating, uninstalling and troubleshooting) is in **[docs/INSTALL.md](docs/INSTALL.md)**.

### Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not required.

```bash
git clone https://github.com/sanjay7978/FileGuard.git && cd FileGuard
scripts/test.sh             # 242 unit and integration tests (Swift Testing)
scripts/run.sh --demo       # build and launch with simulated, clearly labelled data
scripts/run.sh              # build and launch for real use
```

## How it works

```mermaid
flowchart LR
    A[FSEvents<br/>which paths changed] --> B[Bounded queue]
    B --> C[Reconciler<br/>old snapshot vs current state]
    S[Snapshot<br/>lstat metadata only] --> C
    C -->|match by device + inode,<br/>not by name| D[Normalized events<br/>+ confidence + evidence]
    C -->|events dropped?| G[Monitoring gap → rescan]
    D --> E[(Local SQLite history)]
    E --> F[Search · Investigation · Incidents · Recovery · Sessions]
```

macOS FSEvents reports *which paths* changed, but not *what* happened or *which app* did it. FileGuard compares each touched path with its previous snapshot and matches files by their APFS identity (device + inode), so renames and moves are reconstructed even when the name changes completely. Anything it can't confirm is shown as inferred, with its evidence. Details are in [Architecture](docs/ARCHITECTURE.md) and [what FileGuard can and can't detect](docs/MONITORING_ACCURACY.md).

## Quality

- **242 automated tests.** They use real FSEvents and SQLite in disposable folders, and include disk-full, disconnected-drive, crash-replay and hostile-Git-repository tests.
- **[Security review](docs/SECURITY_REVIEW.md)** and **[threat model](docs/THREAT_MODEL.md).** Two code audits were run, and every finding was verified, then fixed or documented.
- **[Performance](docs/PERFORMANCE.md):** measured inside the sandboxed app against the project's targets, with method, hardware and raw data.
- **Reproducible release builds.** The same source and toolchain give a byte-identical binary. Artifacts are checked by `scripts/verify-release.sh`.

## Known limitations

- **No process information.** FileGuard can't tell which app or process changed a file: FSEvents doesn't say, and FileGuard deliberately doesn't use privileged APIs ([ADR-0016](docs/adr/0016-process-attribution-research.md)).
- **No visibility outside the folder.** It can't see where a file went after it left a monitored folder (Finder's *Move to Trash* looks like any other move out).
- **Versions are opt-in.** Optional versions hold a file's content only *after* changes FileGuard observed. Content from before is not available.
- **Memory with large folders.** Memory grows with the number of monitored items (about 1.3 MB per 1,000). It stays under 100 MB up to roughly 50,000 items in the menu bar, and the main window adds about 50 MB.
- **Not notarized.** This beta is signed ad-hoc; see [Release status](docs/RELEASE_READINESS.md).
- **Apple silicon only.** Intel Macs are not supported.

## Documentation

- **Users:** [Install](docs/INSTALL.md) · [Beta tester guide](docs/BETA_TESTING.md) · [What FileGuard can detect](docs/MONITORING_ACCURACY.md)
- **Design:** [Architecture](docs/ARCHITECTURE.md) · [Decision records](docs/adr/) · [Database](docs/DATABASE.md) · [Technical feasibility](docs/TECHNICAL_FEASIBILITY.md)
- **Quality:** [Test plan](docs/TEST_PLAN.md) · [Security review](docs/SECURITY_REVIEW.md) · [Threat model](docs/THREAT_MODEL.md) · [Performance](docs/PERFORMANCE.md)
- **Project:** [Roadmap](ROADMAP.md) · [Changelog](CHANGELOG.md) · [Release process](docs/RELEASE.md) · [Release readiness](docs/RELEASE_READINESS.md) · [Security policy](SECURITY.md) · [Contributing](CONTRIBUTING.md)

## Tech stack

Swift 6 · SwiftUI + AppKit · FSEvents · SQLite (system library, FTS5) · Swift Concurrency (actors) · CryptoKit · UserNotifications · ServiceManagement · Swift Charts · OSLog · Swift Testing. **No third-party dependencies.**

## License

[MIT](LICENSE) © 2026 Sanjay.
