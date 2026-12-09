#!/bin/bash
# Runs every automated check Island has:
#   1. the unit tests (AI Limits, AI Updates, syncType, and the app's own logic in IslandTests)
#   2. Awareness's DSP self-test on simulated audio
# The test build lives outside ~/Documents: codesigning the test bundle fails on Finder metadata there.
set -euo pipefail
cd "$(dirname "$0")/.."
SCRATCH="${ISLAND_TEST_BUILD:-/tmp/island-test-build}"

echo "== Unit tests"
out=$(swift test --scratch-path "$SCRATCH" 2>&1) || { echo "$out" | grep -E "error|failed" ; exit 1; }
echo "$out" | grep -A1 "^Test Suite 'All tests'" | grep Executed | awk '{n+=$2; f+=$5} END {print "   " n " tests, " f " failures"}'

echo "== Awareness self-test"
swift run --scratch-path "$SCRATCH" -c release awareness-selftest 2>&1 | tail -3
