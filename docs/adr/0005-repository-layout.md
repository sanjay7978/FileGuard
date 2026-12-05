# ADR-0005: Repository layout additions

- Status: Accepted (Phase 0)
- Date: 2026-12-05

## Decision
Follow MASTER_SPEC §7, plus:
- `poc/`: disposable experiments (not shipped). Results go in `poc/results/`.
- `docs/MASTER_SPEC.md`: the user's master prompt, saved verbatim as the source of truth.

The Xcode project and the `FileGuard/` source tree are created in Phase 1.
