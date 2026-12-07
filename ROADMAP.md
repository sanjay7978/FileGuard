# ROADMAP.md

Full tasks and acceptance criteria per phase: [docs/MASTER_SPEC.md](docs/MASTER_SPEC.md) §9. Each phase depends on the previous one and needs explicit user approval to begin.

| # | Phase | Depends on | Status |
|---|-------|-----------|--------|
| 0 | Research & technical feasibility (+ FSEvents CLI PoC) | — | Complete |
| 1 | Project foundation (app, menu bar, tests, scripts) | 0 | Complete (SwiftPM; Xcode project deferred, ADR-0006) |
| 2 | File monitoring engine (FSEvents, snapshots, normalization, gaps) | 1 | Complete |
| 3 | Persistent database & file history (SQLite) | 2 | Complete |
| 4 | Native user interface (10 screens + menu bar) | 3 | Complete (Incidents/Recovery/Developer screens are labelled placeholders for Phases 6–8) |
| 5 | File investigation engine (rename/move reconstruction) | 3, 4 | Complete |
| 6 | Smart protection & anomaly detection — **first usable MVP** | 5 | Complete (MVP review: docs/MVP_REVIEW.md; beta: docs/BETA_PLAN.md — internal round 0 done, external testers pending) |
| 7 | Safe recovery & optional versioning | 6 | Complete (ADR-0014) |
| 8 | Developer sessions & cloud diagnostics | 6 | Complete (ADR-0015, ADR-0016) |
| 9 | Security, reliability & performance | 7, 8 | Complete (docs/SECURITY_REVIEW.md, THREAT_MODEL.md, PERFORMANCE.md) |
| 10 | Beta testing & public release | 9 | **Prepared — awaiting owner actions and approval** (docs/RELEASE_READINESS.md): release candidate built and verified, not published; licence, notarization and external beta pending |

Update the Status column when a phase's acceptance criteria are met (or mark Partial / Blocked with reason).
