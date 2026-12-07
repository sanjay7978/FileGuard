<div align="center">

# 🛡️ FileGuard

### A privacy-first black box recorder for your files on macOS

*What happened to my file? Where did it go? Can I get it back?*

![Platform](https://img.shields.io/badge/platform-macOS%2015%2B-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![UI](https://img.shields.io/badge/UI-SwiftUI-0A84FF)
![Status](https://img.shields.io/badge/status-early%20development-orange)
![Privacy](https://img.shields.io/badge/privacy-100%25%20local-34C759)
![Network](https://img.shields.io/badge/network-none-lightgrey)

</div>

---

FileGuard watches **only the folders you choose**. It records what changes in them and rebuilds the story of each file: created, renamed, moved, modified, removed. It warns you when something unusual happens, like 500 files disappearing in 30 seconds, and it is **honest about what it doesn't know**.

> ⚠️ **Early development.** FileGuard is not a usable app yet. **MVP reached (Phase 6):** monitoring, persistent history, search by former names, evidence-based investigation, and explainable alerts for unusual changes. **Phase 7:** safe, verified restores that never overwrite, plus optional per-folder versioning. **Phase 8:** named developer sessions with exportable reports, an optional read-only Git comparison, and cloud-folder diagnostics that never download files. **Phase 9:** security and reliability audit, threat model, and measured performance (0.08 % idle CPU; 74–85 MB in the menu bar for 20,000 files) — see [docs/PERFORMANCE.md](docs/PERFORMANCE.md). A small closed beta is being prepared — see the [beta tester guide](docs/BETA_TESTING.md) and the [MVP review](docs/MVP_REVIEW.md). Follow the [roadmap](ROADMAP.md).

## 📸 Screenshots
<p align="center">
  <img src="docs/screenshots/dashboard-dark.jpg" width="49%" alt="Dashboard (dark)"/>
  <img src="docs/screenshots/dashboard-light.jpg" width="49%" alt="Dashboard (light)"/>
  <img src="docs/screenshots/search-dark.jpg" width="49%" alt="Find a file by a former name"/>
  <img src="docs/screenshots/file-details-dark.jpg" width="49%" alt="File history inspector"/>
  <img src="docs/screenshots/incidents-dark.jpg" width="98%" alt="Incident review"/>
</p>
<p align="center"><sub>Shown in demo mode: every item is simulated and labelled <b>DEMO</b>.</sub></p>

## ✨ Why FileGuard?

| You ask… | FileGuard answers (planned) |
|---|---|
| "Where is `Assignment.pdf`?" | *Renamed to `DBMS_Assignment.pdf` at 14:02, moved to `Documents/College` at 14:05. It is there now.* |
| "Was this deleted?" | *It left the monitored folder at 09:12. It may be in the Trash or another folder, and FileGuard can't tell which.* |
| "What did my AI coding agent change?" | *Session report: 12 created, 30 modified, 3 removed, 2 untracked files.* |
| "Is this normal?" | *Incident: 1,240 files removed from `Photos/` in 40 s, compared with a normal of about 5 per hour.* |

### Principles
- 🔒 **Privacy-first and local-only.** No accounts, no cloud, no telemetry, and it works fully offline.
- 🎯 **Least privilege.** Only folders you pick. No Full Disk Access and no root helpers.
- 🧭 **Honest.** Every conclusion is labelled **observed**, **inferred** or **unknown**, and gaps in monitoring are shown, never hidden.
- 🧹 **Non-destructive.** It never writes into, modifies or deletes your files, and it never overwrites when restoring.
- 🪶 **Lightweight.** Event-driven with no polling. In the proof of concept, watching about 10k files used about 0.03 % CPU while idle.

FileGuard is **not** an antivirus and **not** a backup tool. It complements Time Machine and macOS security.

## 🔬 How it works

```mermaid
flowchart LR
    A[FSEvents<br/>which paths changed] --> B[Bounded queue]
    B --> C[Reconciler<br/>old snapshot vs current state]
    S[Snapshot<br/>lstat metadata only] --> C
    C -->|match by device + inode,<br/>not by name| D[Normalized events<br/>+ confidence + evidence]
    C -->|events dropped?| G[Monitoring gap → rescan]
    D --> E[(Local SQLite history)]
    E --> F[Search · Investigation · Incidents · Recovery guidance]
```

macOS **FSEvents** tells us *which paths* changed. It doesn't say *what* happened, and it never says *which app* did it. FileGuard compares each touched path with its previous snapshot and matches files by their APFS identity (device + inode). That lets it reconstruct renames and moves even when the name changes completely.

### Proof-of-concept results (Phase 0)
**27 / 27 controlled scenarios pass** (plus one information-only probe). The table shows a selection; the full results are in [`poc/results`](poc/results/scenario-results.md).

| Scenario | Result |
|---|---|
| Rename, then move (`Assignment.pdf` → `DBMS_Assignment.pdf` → `College/`) | ✅ chain linked by identity |
| Folder rename with contents | ✅ one event, children implied |
| Atomic save (temp file renamed over original) | ✅ detected as *replaced* |
| Unicode (NFD/NFC), emoji, CJK, case-only renames | ✅ |
| Hard links, symlinks (never followed outside) | ✅ |
| Burst: 10,000 deletes with **real** FSEvents drops | ✅ 10,000 / 10,000 recovered by rescan |
| Changes made while not running | ✅ replayed from FSEvents history |
| Search 100,000 events by a file's **former** name | ✅ ~3 ms (SQLite FTS5 trigram) |

Read the full analysis in [docs/TECHNICAL_FEASIBILITY.md](docs/TECHNICAL_FEASIBILITY.md), including the things FSEvents **cannot** tell us.

## 🧱 Build the app

Requires macOS 15+ and Swift 6 (Xcode **or** just the Command Line Tools: `xcode-select --install`).

```bash
git clone https://github.com/sanjay7978/FileGuard.git && cd FileGuard
scripts/test.sh            # 187 unit, integration and benchmark tests (Swift Testing)
scripts/run.sh --demo      # build a sandboxed FileGuard.app and launch it with simulated data
```

A shield icon appears in the menu bar. Click **Add Folder…** to choose a folder to monitor (use a test folder, e.g. one made by `scripts/create-test-workspace.sh`). Everything in `--demo` mode is clearly labelled as simulated. See [what FileGuard can and can't detect](docs/MONITORING_ACCURACY.md).

## 🚀 Try the proof of concept

Requires macOS 15+ and the Xcode Command Line Tools (`xcode-select --install`).

```bash
cd poc/fsevents-poc
swift build -c release

# Automated tests in a temporary sandbox folder (~40 s)
./.build/release/fgpoc scenarios

# Watch a disposable test folder live, then rename/move/delete files in it
mkdir -p ~/FileGuardTest
./.build/release/fgpoc watch ~/FileGuardTest
```

More detail is in [poc/README.md](poc/README.md).

## 🗺️ Roadmap

| Phase | | Status |
|---|---|---|
| 0 | Research, feasibility and FSEvents proof of concept | ✅ Done |
| 1 | App foundation (SwiftUI app, menu bar, tests) | ✅ Done |
| 2 | Monitoring engine | ✅ Done |

| 3 | Persistent history (SQLite) | ✅ Done |
| 4 | Native UI | ✅ Done |
| 5 | File investigation | ✅ Done |
| 6 | Anomaly detection (**first MVP**) | ✅ Done |
| 7 | Safe recovery and optional versioning | 🔜 Next |
| 8 | Developer sessions and cloud diagnostics | ⏳ |
| 9 | Security, reliability and performance | ⏳ |
| 10 | Beta and public release | ⏳ |

Details and acceptance criteria are in [ROADMAP.md](ROADMAP.md).

## 📚 Documentation

- [Architecture](docs/ARCHITECTURE.md) · [Decision records](docs/adr/)
- [Research notes](docs/RESEARCH.md) · [Technical feasibility](docs/TECHNICAL_FEASIBILITY.md)
- [Competitor analysis](docs/COMPETITOR_ANALYSIS.md) · [Product requirements](docs/PRODUCT_REQUIREMENTS.md)
- [Test plan](docs/TEST_PLAN.md) · [User validation plan](docs/USER_VALIDATION_PLAN.md)
- [Project state](PROJECT_STATE.md) · [Instructions for contributors and AI agents](AGENTS.md)

## 🛠 Tech stack

Swift 6 · SwiftUI + AppKit · FSEvents · SQLite (system library, FTS5) · Swift Concurrency · OSLog · Swift Testing · **zero third-party dependencies**

## ⚖️ Honest limitations

- FileGuard can't tell **which app or process** changed a file (FSEvents doesn't say).
- It can't see where a file went after it **left** a monitored folder, including Finder's *Move to Trash*.
- It can't recover contents that were overwritten before it saved a copy. "Removed" never means "gone forever", and it never means "safe" either.

## 📄 License

No license has been chosen yet; one will be added before the first release. Until then, all rights are reserved by the author.

---

<div align="center"> · Made for macOS
</div>
