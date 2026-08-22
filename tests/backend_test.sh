#!/usr/bin/env bash
#
# tests/backend_test.sh - the bundled obsidian-markdown backend, end to end.
#
# Exercises the backend exactly the way the front-end does: verb on argv,
# options in the environment, JSON on stdout.

set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/helpers/test_helper.sh"

echo "Running backend_test.sh:"
setup_work_dir

habits_file="$HOME/vault/Habits.md"
export HABITGRID_OPT_FILE="$habits_file"
export HABITGRID_TODAY="2026-08-21"

# --------------------------------------------------------------------------
# A missing file is created from the SPEC seed template
# --------------------------------------------------------------------------
assert_path_missing "$habits_file"
output="$("$MARKDOWN_BACKEND" list)"
assert_file_exists "$habits_file"
pass "list creates a missing habit file"

assert_eq "$(printf '%s' "$output" | json_field habits.0.name)" "water"
assert_eq "$(printf '%s' "$output" | json_field habits.1.name)" "exercise"
assert_eq "$(printf '%s' "$output" | json_field habits.2.name)" "read"
pass "the seeded file lists the three SPEC habits"

assert_eq "$(printf '%s' "$output" | json_field habits.0.goal)" "8"
assert_eq "$(printf '%s' "$output" | json_field habits.0.today)" "0"
pass "list reports goal and today's count"

assert_contains "$(cat "$habits_file")" "### 2026-08-21" "seed uses the date it was told"
pass "the seed's log section is dated today"

# --------------------------------------------------------------------------
# increment
# --------------------------------------------------------------------------
output="$("$MARKDOWN_BACKEND" increment water)"
assert_eq "$(printf '%s' "$output" | json_field name)" "water"
assert_eq "$(printf '%s' "$output" | json_field today)" "1"
pass "increment prints the updated habit object"

"$MARKDOWN_BACKEND" increment water >/dev/null
assert_contains "$(cat "$habits_file")" "- water: 2"
pass "a second increment writes 2 to the file"

assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.0.today)" "2"
pass "list reads back what increment wrote"

assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.0.history.2026-08-21)" "2"
pass "history carries today's count"

# --------------------------------------------------------------------------
# decrement: the optional verb behind the panel's hidden undo
# --------------------------------------------------------------------------
output="$("$MARKDOWN_BACKEND" decrement water)"
assert_eq "$(printf '%s' "$output" | json_field today)" "1"
pass "decrement lowers the count"

"$MARKDOWN_BACKEND" decrement water >/dev/null
assert_eq "$("$MARKDOWN_BACKEND" decrement water | json_field today)" "0"
pass "decrement floors at 0 instead of going negative"

assert_not_contains "$(cat "$habits_file")" "- exercise:" "no line should have been invented"
"$MARKDOWN_BACKEND" decrement exercise >/dev/null
assert_not_contains "$(cat "$habits_file")" "- exercise:"
pass "decrement never creates a line for an unlogged habit"

# --------------------------------------------------------------------------
# History covers the display window, and nothing older
# --------------------------------------------------------------------------
cat >"$habits_file" <<'MARKDOWN'
# Habits

## Definitions

- water | goal: 8

## Log

### 2026-08-20

- water: 4

### 2024-01-01

- water: 9
MARKDOWN

history="$("$MARKDOWN_BACKEND" list | python3 -c 'import json,sys; print(json.load(sys.stdin)["habits"][0]["history"])')"
assert_contains "$history" "'2026-08-20': 4"
assert_not_contains "$history" "2024-01-01" "days older than the window are not reported"
pass "history is limited to the requested window"

assert_eq "$("$MARKDOWN_BACKEND" --history-days 1 list | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["habits"][0]["history"]))')" "0"
pass "--history-days narrows the window"

# --------------------------------------------------------------------------
# Unrecognised content survives a write
# --------------------------------------------------------------------------
cat >"$habits_file" <<'MARKDOWN'
---
tags: [habits]
---

# Habits

## Definitions

- water | goal: 8

## Notes

Keep this prose exactly as it is.

## Log

### 2026-08-21

- water: 1
- water: 99
MARKDOWN

cp "$habits_file" "$WORK_DIR/before.md"
"$MARKDOWN_BACKEND" increment water >/dev/null

assert_contains "$(cat "$habits_file")" "tags: [habits]"
assert_contains "$(cat "$habits_file")" "Keep this prose exactly as it is."
assert_contains "$(cat "$habits_file")" "- water: 99"
pass "unknown lines and duplicates survive an increment"

changed="$(diff "$WORK_DIR/before.md" "$habits_file" | grep -c '^[<>]' || true)"
assert_eq "$changed" "2" "one line replaced means one - and one + in the diff"
pass "exactly one line changed"

# --------------------------------------------------------------------------
# Errors follow the contract: non-zero exit, message on stderr
# --------------------------------------------------------------------------
set +e
stderr_output="$("$MARKDOWN_BACKEND" increment "bad:name" 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "must not contain"
pass "a habit name with a colon is refused"

set +e
"$MARKDOWN_BACKEND" nonsense >/dev/null 2>&1
status=$?
set -e
[[ "$status" -ne 0 ]] || fail "an unknown verb should fail"
pass "an unknown verb exits non-zero"

# --------------------------------------------------------------------------
# No temporary files are left in the (Syncthing-watched) directory
# --------------------------------------------------------------------------
leftovers="$(find "$HOME/vault" -name '.habitgrid-*' -o -name '*.tmp' | wc -l)"
assert_eq "$leftovers" "0"
pass "no temporary files are left beside the habit file"

finish
