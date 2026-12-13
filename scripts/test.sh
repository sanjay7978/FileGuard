#!/usr/bin/env bash
# Run all automated tests (unit + integration). Extra args go to `swift test`, e.g. --filter AppModel
source "$(dirname "$0")/_common.sh"
swift test ${TEST_FLAGS[@]+"${TEST_FLAGS[@]}"} "$@"
