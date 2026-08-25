#!/usr/bin/env bash
#
# tests/motion_test.sh - the panel's change gesture, in a real QML engine.
#
# The other suites drive the CLI; this one drives the QML. It runs the real
# Panel.qml and ContributionGraph.qml under Qt's own test runner, with
# Quickshell's Process replaced by a fake habitgrid that keeps the file in
# memory (tests/qml/stubs) -- so the burst gate, the write queue, the refusal
# and the roll are exercised at real animation speeds, with no compositor and
# no habit file.
#
# The suites themselves are tests/qml/tst_*.qml.

set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/helpers/test_helper.sh"

echo "Running motion_test.sh:"

RUNNER=/usr/lib/qt6/bin/qmltestrunner
STUBS="$TESTS_DIR/qml/stubs"

if [[ ! -x "$RUNNER" ]]; then
  echo "  - Qt 6's qmltestrunner is not installed, skipping the motion suite"
  finish
  exit 0
fi

# One directory holding the plugin's QML beside the suites: QML resolves a
# component from the directory its own file sits in, so a test that
# instantiates Panel.qml has to stand next to it.
work="$(mktemp -d "/tmp/habitgrid-motion.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
ln -s "$PLUGIN_DIR"/*.qml "$work/"
cp "$TESTS_DIR"/qml/tst_*.qml "$work/"

# QT_FORCE_STDERR_LOGGING keeps QML's console output attached when there is no
# terminal on the other end, which is how a failure explains itself here.
set +e
output="$(cd "$work" && QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1 \
  "$RUNNER" -import "$STUBS" -input . 2>&1)"
status=$?
set -e

if [[ $status -ne 0 ]]; then
  printf '%s\n' "$output" >&2
  fail "the QML motion suites reported failures"
fi

# Each test function is one behaviour verified, which is what a check is
# everywhere else in this suite.
while IFS= read -r line; do
  name="${line##*::}"
  name="${name%()}"
  case "$name" in
    initTestCase | cleanupTestCase) continue ;;
  esac
  pass "$(printf '%s' "${name#test_}" | tr '_' ' ')"
done < <(printf '%s\n' "$output" | grep '^PASS' || true)

if ((CHECKS == 0)); then
  printf '%s\n' "$output" >&2
  fail "the QML motion suites ran nothing"
fi

finish
