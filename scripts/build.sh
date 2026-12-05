#!/usr/bin/env bash
# Build the FileGuard package. Usage: scripts/build.sh [debug|release]
source "$(dirname "$0")/_common.sh"
swift build -c "${1:-debug}"
