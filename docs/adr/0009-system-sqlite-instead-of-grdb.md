# ADR-0009: System SQLite via a thin in-house wrapper instead of GRDB.swift

- Status: Accepted (Phase 3)
- Date: 2026-12-05

## Context
The spec proposes "SQLite using GRDB.swift, subject to dependency review". Review criteria: security/supply chain, licensing, binary size, required features, maintenance cost.

The macOS system library (verified on this Mac) is **SQLite 3.54.0**, compiled with FTS5 and the **trigram** tokenizer, THREADSAFE=2.

| | GRDB.swift | System SQLite + wrapper |
|---|---|---|
| Supply chain | Third-party code fetched from GitHub (MIT, well maintained) | None: ships with macOS |
| Features we need (transactions, WAL, migrations, FTS5 trigram) | Yes | Yes (verified) |
| Code to maintain | Less | About 250 lines (`SQLite.swift`) plus explicit SQL |
| Concurrency | DatabasePool / readers | One connection owned by an actor (adequate at our scale, measured) |
| Network needed to build | Yes (first fetch) | No |

## Decision
Use the system `SQLite3` module through `SQLiteConnection`/`SQLiteStatement`:
- Strict bound parameters only (values never interpolated into SQL).
- Cached prepared statements.
- `BEGIN IMMEDIATE` transactions with savepoints for nesting and automatic rollback on throw.
- Typed `SQLiteError` that recognizes corruption and disk-full conditions.

Migrations use our own `Migrator`: forward-only, one transaction per version, tracked in `PRAGMA user_version` plus a `schema_migrations` log, refusing databases newer than the app.

## Consequences
- FileGuard has **zero third-party dependencies**: nothing to license-review, no package fetch, smaller attack surface.
- We own a small amount of low-level code, covered by the 21 database unit tests, 6 integration tests and the benchmark.
- If concurrent readers become necessary (Phase 4 UI under heavy load), add a second read-only WAL connection in a separate actor. Measured query times (≤6 ms on 100k events) do not require it yet.
- Revisit GRDB if the wrapper grows beyond its current narrow scope.
