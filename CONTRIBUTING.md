# Contributing

Thanks for your interest! FileGuard is developed in phases (see [ROADMAP.md](ROADMAP.md)). Please open an issue to discuss a change before sending a pull request.

## Setup
Requires macOS 15+ and Swift 6 (Xcode or the Command Line Tools).
```bash
scripts/build.sh            # build
scripts/test.sh             # unit + integration tests
scripts/run.sh --demo       # build the sandboxed .app and launch it with simulated data
```

## Rules
Read [AGENTS.md](AGENTS.md); it applies to humans and AI agents alike. In short:
- Keep logic in `FileGuardCore`. Views stay thin.
- Never test against real personal folders. Use temporary workspaces.
- Every conclusion shown to users must carry its confidence. "Removed" ≠ "deleted".
- Don't weaken tests to make them pass.
