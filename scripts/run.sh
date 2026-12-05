#!/usr/bin/env bash
# Build and launch the app. Usage: scripts/run.sh [--demo]
source "$(dirname "$0")/_common.sh"
"$ROOT/scripts/build-app.sh" release
open -n "$ROOT/build/FileGuard.app" --args "$@"
