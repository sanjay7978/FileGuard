# Project descriptions for a résumé or portfolio

These are accurate as of 0.1.0 beta 1 (2026-12-08). Every number comes from the repository's measured results (docs/PERFORMANCE.md, docs/TEST_PLAN.md). Keep them accurate when you reuse them:
- don't call FileGuard "released", "notarized", "on the App Store" or "used by N people" until that is true;
- don't describe the beta as externally tested until a beta round has actually happened.

## One line

**FileGuard:** a privacy-first macOS file-activity recorder (Swift 6, SwiftUI, FSEvents, SQLite). It reconstructs renames and moves by file identity, explains unusual activity, and restores files safely; it is sandboxed, offline and has no dependencies.

## Short (3 bullets)

- Built a sandboxed macOS app in Swift 6, SwiftUI and FSEvents that records changes in user-chosen folders and reconstructs each file's history across renames and moves by APFS identity (device + inode). Searching 100,000 events by a former filename takes about 3 ms (SQLite FTS5).
- Designed explainable, rule-based incident detection and safe recovery. Restores are verified with SHA-256 and never overwrite (exclusive rename). Every conclusion is labelled observed, inferred or unknown, with monitoring gaps made visible.
- Ran a security and reliability review with a threat model: found and fixed 15 concurrency and data-integrity issues, including a transaction bug that broke all writes after a failed commit, and quadratic incident detection (28× faster). Measured 0.08 % idle CPU and wrote 242 automated tests, including disk-full, drive-disconnection and crash-replay tests.

## Longer (portfolio)

FileGuard is a native macOS 15+ app (Swift 6 strict concurrency, SwiftUI with AppKit) that acts as a "black box recorder" for the folders a user chooses. Main pieces:

- **Monitoring engine.** It turns FSEvents path notifications into normalized events: created, modified, renamed, moved, replaced or removed.
  - It reconciles against an `lstat` snapshot and matches files by device and inode.
  - It uses bounded queues with overflow rescans, per-folder checkpoints that resume after restarts, and visible monitoring gaps.
  - It replicates 27 of 27 scenarios from its proof of concept, including atomic saves, Unicode and case-only renames, hard links, and 10,000-file bursts with real FSEvents drops.
- **Persistence.** The system SQLite library through a small in-house wrapper (no third-party dependencies):
  - transactional writes, with persistence before notification;
  - forward-only migrations;
  - FTS5 trigram search by current or former names;
  - retention by age and size.
- **Investigation and incidents.**
  - Evidence-cited timelines for every file.
  - Sliding-window rules (bulk removal, mass edits and renames, important locations, unusual activity against a baseline) that group events and rate-limit alerts.
- **Recovery.**
  - Opt-in, quota-limited, content-addressed versioning.
  - Backup-folder search.
  - Restores that never overwrite and are verified by SHA-256.
- **Developer sessions.**
  - Session reports built only from stored events, with an optional read-only Git comparison that is hardened against hostile repository configuration.
  - Changes are deliberately never attributed to a process, after researching Endpoint Security's entitlement requirements.
- **Cloud diagnostics.** Metadata only (`SF_DATALESS` and URL resource values), never downloading a file.
- **Quality.**
  - 242 tests using Swift Testing, including real disk-image disk-full and drive-detach tests.
  - Two code audits with a threat model.
  - An in-sandbox benchmark harness: 0.08 % idle CPU, 74–85 MB with 20,000 files, worst main-thread stall 58 ms.
  - Reproducible (byte-identical) release builds, a release verification script and CI.

**Skills shown:** Swift 6 concurrency (actors, reentrancy, Sendable), macOS APIs (FSEvents, App Sandbox, security-scoped bookmarks, SMAppService, CryptoKit, UserNotifications), SQLite design and migrations, performance profiling (`sample`, footprint), secure file handling (`O_NOFOLLOW_ANY`, exclusive rename, TOCTOU), threat modelling, test design for asynchronous filesystem code, and technical writing.
