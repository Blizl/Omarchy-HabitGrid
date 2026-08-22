#!/usr/bin/env bash
#
# tests/helpers/test_helper.sh - assertions and a scratch environment.
#
# Sourced by every *_test.sh suite. Nothing in here ever touches the real
# habit file, the real config, or the real Syncthing vault: suites run against
# a throwaway HOME under /tmp.

set -euo pipefail

TESTS_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
PLUGIN_DIR="$(cd -- "$TESTS_DIR/.." && pwd -P)"
HABITGRID="$PLUGIN_DIR/bin/habitgrid"
MARKDOWN_BACKEND="$PLUGIN_DIR/bin/habitgrid-obsidian-markdown"
FAKE_BACKEND="$TESTS_DIR/fixtures/fake-backend"
export TESTS_DIR PLUGIN_DIR HABITGRID MARKDOWN_BACKEND FAKE_BACKEND

WORK_DIR=""
CHECKS=0

setup_work_dir() {
  WORK_DIR="$(mktemp -d "/tmp/habitgrid-test.XXXXXX")"
  trap 'cleanup_work_dir' EXIT
  export HOME="$WORK_DIR/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  mkdir -p -- "$XDG_CONFIG_HOME/habitgrid" "$HOME/vault"
}

cleanup_work_dir() {
  if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
    rm -rf -- "$WORK_DIR"
  fi
}

# Write ~/.config/habitgrid/config.json from stdin.
write_config() {
  cat >"$XDG_CONFIG_HOME/habitgrid/config.json"
}

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

pass() {
  CHECKS=$((CHECKS + 1))
  printf '  ✓ %s\n' "$*"
}

finish() {
  printf '# checks: %d\n' "$CHECKS"
}

assert_eq() {
  local actual="$1" expected="$2" msg="${3:-}"
  if [[ "$actual" != "$expected" ]]; then
    fail "${msg:+$msg: }expected [$expected], got [$actual]"
  fi
}

assert_contains() {
  local haystack="$1" needle="$2" msg="${3:-}"
  if [[ "$haystack" != *"$needle"* ]]; then
    fail "${msg:+$msg: }expected to find [$needle] in: $haystack"
  fi
}

assert_not_contains() {
  local haystack="$1" needle="$2" msg="${3:-}"
  if [[ "$haystack" == *"$needle"* ]]; then
    fail "${msg:+$msg: }expected NOT to find [$needle] in: $haystack"
  fi
}

assert_file_exists() {
  [[ -f "$1" ]] || fail "expected file to exist: $1"
}

assert_path_missing() {
  [[ ! -e "$1" ]] || fail "expected path NOT to exist: $1"
}

assert_exit_code() {
  local expected="$1" actual="$2" msg="${3:-}"
  [[ "$expected" == "$actual" ]] || fail "${msg:+$msg: }expected exit $expected, got $actual"
}

# Read a dotted path out of a JSON document on stdin: `json_field habits.0.name`.
json_field() {
  python3 -c '
import json, sys
value = json.load(sys.stdin)
for part in sys.argv[1].split("."):
    value = value[int(part)] if part.isdigit() else value[part]
print(value)
' "$1"
}
