#!/usr/bin/env bash
# Runs `swift test` under a hard time limit, so a hung test can never leave a test helper spinning.
#
# Usage: scripts/run-tests.sh [swift test arguments, for example --filter PersistenceTests]
# Environment: UTTER_TEST_TIMEOUT (seconds, default 600), UTTER_SCRATCH (SwiftPM scratch path, default .build),
#              DEVELOPER_DIR (defaults to Xcode-beta in /Applications or ~/Downloads, then xcode-select).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  for xcode in /Applications/Xcode-beta.app "$HOME/Downloads/Xcode-beta.app"; do
    if [[ -d "$xcode/Contents/Developer" ]]; then
      export DEVELOPER_DIR="$xcode/Contents/Developer"
      break
    fi
  done
fi
SCRATCH="${UTTER_SCRATCH:-.build}"
LIMIT="${UTTER_TEST_TIMEOUT:-600}"
mkdir -p "$SCRATCH"
# Keep the path as given (/tmp, not /private/tmp), or SwiftPM sees a second root for the same build.
SCRATCH_ABS="$(cd "$SCRATCH" && pwd)"
SCRATCH_REAL="$(cd "$SCRATCH" && pwd -P)"

# Job control puts swift test in its own process group, so one signal stops it and its test helper.
set -m
swift test --scratch-path "$SCRATCH_ABS" "$@" &
pid=$!
trap 'kill -TERM -- -"$pid" 2>/dev/null' INT TERM
(
  trap 'kill "$sleeper" 2>/dev/null; exit 0' TERM
  sleep "$LIMIT" &
  sleeper=$!
  wait "$sleeper"
  echo "run-tests: still running after ${LIMIT}s, stopping it" >&2
  kill -TERM -- -"$pid" 2>/dev/null
  sleep 5
  kill -KILL -- -"$pid" 2>/dev/null
) &
watchdog=$!
wait "$pid"
status=$?
kill -TERM "$watchdog" 2>/dev/null
wait "$watchdog" 2>/dev/null
# A helper that outlived swift test (Ctrl+C, a crash) is stopped as well.
pkill -KILL -f "swiftpm-testing-helper.*$SCRATCH_ABS" 2>/dev/null
pkill -KILL -f "swiftpm-testing-helper.*$SCRATCH_REAL" 2>/dev/null
exit "$status"
