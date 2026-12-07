#!/usr/bin/env bash
# Kept for compatibility: the release pipeline is scripts/release.sh (ZIP + DMG + SHA256SUMS + BUILD_INFO + verify).
exec "$(dirname "$0")/release.sh" "${1:-beta.1}"
