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
# add: a new habit definition, which is what the panel's + button runs
# --------------------------------------------------------------------------
assert_eq "$("$MARKDOWN_BACKEND" list | json_field canAdd)" "True"
pass "list advertises that this backend can define new habits"

output="$("$MARKDOWN_BACKEND" add stretch)"
assert_eq "$(printf '%s' "$output" | json_field name)" "stretch"
assert_eq "$(printf '%s' "$output" | json_field today)" "0"
pass "add prints the new habit object"

assert_contains "$(cat "$habits_file")" "- read | goal: 1
- stretch"
pass "the definition is appended after the habits already there"

assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.3.name)" "stretch"
pass "the new habit is the last chip, not the first"

assert_eq "$("$MARKDOWN_BACKEND" increment stretch | json_field today)" "1"
pass "the habit it created can be logged straight away"

cp "$habits_file" "$WORK_DIR/before-refused.md"

set +e
stderr_output="$("$MARKDOWN_BACKEND" add stretch 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "already defined"
pass "a habit that already exists is refused"

# Creating is the one judgement that ignores case, and the refusal names the
# spelling already in the file so the fix is obvious.
set +e
stderr_output="$("$MARKDOWN_BACKEND" add STRETCH 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "habit 'stretch' is already defined"
pass "a habit that differs only in case is refused, naming the one that exists"

set +e
stderr_output="$("$MARKDOWN_BACKEND" add "goal: 8" 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "must not contain"
pass "a name with a forbidden character is refused"

set +e
"$MARKDOWN_BACKEND" add "   " >/dev/null 2>&1
status=$?
set -e
assert_exit_code 1 "$status"
pass "an empty name is refused"

assert_eq "$(diff "$WORK_DIR/before-refused.md" "$habits_file" | wc -l)" "0"
pass "a refused add leaves the file untouched"

# --------------------------------------------------------------------------
# add --goal: SPEC's `| goal: N`, which is the only way a habit gets one
# --------------------------------------------------------------------------
output="$("$MARKDOWN_BACKEND" add pushups --goal 20)"
assert_eq "$(printf '%s' "$output" | json_field name)" "pushups"
assert_eq "$(printf '%s' "$output" | json_field goal)" "20"
assert_contains "$(cat "$habits_file")" "- pushups | goal: 20"
pass "add --goal writes the SPEC grammar and reports the goal back"

assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.4.goal)" "20"
pass "the goal is read back by list"

assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.3.goal)" "None"
pass "a habit added without --goal still has none"

cp "$habits_file" "$WORK_DIR/before-bad-goal.md"
for bad_goal in "abc" "-3" "" "8.5"; do
  set +e
  stderr_output="$("$MARKDOWN_BACKEND" add "goal-test" --goal "$bad_goal" 2>&1 >/dev/null)"
  status=$?
  set -e
  assert_exit_code 1 "$status" "goal [$bad_goal] should be refused"
  assert_contains "$stderr_output" "goal must be a positive whole number" "goal [$bad_goal]"
done
pass "a goal that is not a positive whole number is refused"

# 0 is the one bad goal a user means something by, so it gets its own answer.
set +e
stderr_output="$("$MARKDOWN_BACKEND" add "goal-test" --goal 0 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "leave it out"
pass "a goal of 0 is answered with the alternative, not a rule"

assert_eq "$(diff "$WORK_DIR/before-bad-goal.md" "$habits_file" | wc -l)" "0"
pass "a refused goal leaves the file untouched"

# --------------------------------------------------------------------------
# set-goal: the panel's `e`, which edits the goal and nothing else
# --------------------------------------------------------------------------
assert_eq "$("$MARKDOWN_BACKEND" list | json_field canSetGoal)" "True"
pass "list advertises that this backend can change goals"

output="$("$MARKDOWN_BACKEND" set-goal pushups 30)"
assert_eq "$(printf '%s' "$output" | json_field name)" "pushups"
assert_eq "$(printf '%s' "$output" | json_field goal)" "30"
assert_contains "$(cat "$habits_file")" "- pushups | goal: 30"
assert_not_contains "$(cat "$habits_file")" "- pushups | goal: 20"
pass "set-goal rewrites the goal and reports the habit back"

"$MARKDOWN_BACKEND" set-goal stretch 5 >/dev/null
assert_contains "$(cat "$habits_file")" "- stretch | goal: 5"
pass "a habit that had no goal gains one in SPEC's grammar"

assert_eq "$("$MARKDOWN_BACKEND" set-goal stretch 0 | json_field goal)" "None"
assert_contains "$(cat "$habits_file")" "- stretch
"
assert_not_contains "$(cat "$habits_file")" "- stretch | goal"
pass "a goal of 0 takes the goal off instead of being refused"

"$MARKDOWN_BACKEND" set-goal pushups 20 >/dev/null
assert_eq "$("$MARKDOWN_BACKEND" set-goal pushups "" | json_field goal)" "None"
assert_contains "$(cat "$habits_file")" "- pushups
"
pass "an empty goal clears it too, the way an emptied field does"

# The habit keeps its place in the list: retargeting is not delete-and-re-add.
assert_eq "$("$MARKDOWN_BACKEND" list | python3 -c 'import json,sys; print([h["name"] for h in json.load(sys.stdin)["habits"]])')" "['water', 'exercise', 'read', 'stretch', 'pushups']"
pass "a retargeted habit stays exactly where it was in the chip row"

"$MARKDOWN_BACKEND" set-goal pushups 20 >/dev/null
assert_contains "$(cat "$habits_file")" "- pushups | goal: 20"
pass "a cleared goal can be given back"

# A line the user wrote by hand keeps its own spacing: only the goal is ours.
handwritten="$WORK_DIR/handwritten.md"
printf '## Definitions\n\n-   Morning  Caf\xc3\xa9  |  goal:  3\n' >"$handwritten"
"$MARKDOWN_BACKEND" --file "$handwritten" set-goal "Morning  Café" 9 >/dev/null
assert_contains "$(cat "$handwritten")" "-   Morning  Café | goal: 9"
pass "only the goal is rewritten; the name keeps its spelling and spacing"

cp "$habits_file" "$WORK_DIR/before-refused-goal.md"

set +e
stderr_output="$("$MARKDOWN_BACKEND" set-goal nowhere 5 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "not defined"
pass "changing the goal of a habit that is not defined is refused"

for bad_goal in "abc" "-3" "8.5"; do
  set +e
  stderr_output="$("$MARKDOWN_BACKEND" set-goal pushups "$bad_goal" 2>&1 >/dev/null)"
  status=$?
  set -e
  assert_exit_code 1 "$status" "goal [$bad_goal] should be refused"
  assert_contains "$stderr_output" "goal must be a positive whole number" "goal [$bad_goal]"
done
pass "a new goal that is not a positive whole number is refused"

set +e
stderr_output="$("$MARKDOWN_BACKEND" set-goal "bad:name" 5 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "must not contain"
pass "a name with a forbidden character is refused by set-goal too"

set +e
"$MARKDOWN_BACKEND" set-goal pushups >/dev/null 2>&1
status=$?
set -e
[[ "$status" -ne 0 ]] || fail "set-goal without a goal should fail"
pass "the goal is required, so a missing argument never silently clears one"

assert_eq "$(diff "$WORK_DIR/before-refused-goal.md" "$habits_file" | wc -l)" "0"
pass "a refused set-goal leaves the file untouched"

# --------------------------------------------------------------------------
# rename: the other half of the panel's `e` -- the log follows the name
# --------------------------------------------------------------------------
assert_eq "$("$MARKDOWN_BACKEND" list | json_field canRename)" "True"
pass "list advertises that this backend can rename habits"

"$MARKDOWN_BACKEND" increment stretch >/dev/null
counted="$("$MARKDOWN_BACKEND" increment stretch | json_field today)"

output="$("$MARKDOWN_BACKEND" rename stretch reach)"
assert_eq "$(printf '%s' "$output" | json_field name)" "reach"
assert_eq "$(printf '%s' "$output" | json_field today)" "$counted" "the history came with it"
assert_contains "$(cat "$habits_file")" "- reach"
assert_not_contains "$(cat "$habits_file")" "stretch"
pass "rename rewrites the definition and every log line, and reports the habit back"

assert_eq "$("$MARKDOWN_BACKEND" list | python3 -c 'import json,sys; print([h["name"] for h in json.load(sys.stdin)["habits"]])')" "['water', 'exercise', 'read', 'reach', 'pushups']"
pass "a renamed habit stays exactly where it was in the chip row"

# The user's own line, on both sides of the file: only the name is ours.
renaming="$WORK_DIR/renaming.md"
printf '## Definitions\n\n-   Morning  Caf\xc3\xa9  |  goal:  3\n\n## Log\n\n### 2026-08-21\n\n-  Morning  Caf\xc3\xa9 :  2\n' >"$renaming"
"$MARKDOWN_BACKEND" --file "$renaming" rename "Morning  Café" "Evening Café" >/dev/null
assert_contains "$(cat "$renaming")" "-   Evening Café  |  goal:  3"
assert_contains "$(cat "$renaming")" "-  Evening Café :  2"
pass "only the name is rewritten; the goal and the counts keep their own spacing"

# A no-op must not touch the file at all: it lives in a synced folder, and an
# atomic write replaces the inode, so the inode is the proof.
before_inode="$(stat -c %i "$renaming")"
"$MARKDOWN_BACKEND" --file "$renaming" rename "Evening Café" "Evening Café" >/dev/null
assert_eq "$(stat -c %i "$renaming")" "$before_inode"
pass "renaming a habit to the name it already has writes nothing at all"

cp "$habits_file" "$WORK_DIR/before-refused-rename.md"

set +e
stderr_output="$("$MARKDOWN_BACKEND" rename nowhere somewhere 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "not defined"
pass "renaming a habit that is not defined is refused"

set +e
stderr_output="$("$MARKDOWN_BACKEND" rename reach WATER 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "habit 'water' is already defined"
pass "a collision is refused naming the spelling that already exists"

set +e
stderr_output="$("$MARKDOWN_BACKEND" rename reach "bad:name" 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "must not contain"
pass "a new name with a forbidden character is refused"

set +e
"$MARKDOWN_BACKEND" rename reach >/dev/null 2>&1
status=$?
set -e
[[ "$status" -ne 0 ]] || fail "rename without a new name should fail"
pass "the new name is required, so a missing argument never renames anything"

assert_eq "$(diff "$WORK_DIR/before-refused-rename.md" "$habits_file" | wc -l)" "0"
pass "a refused rename leaves the file untouched"

"$MARKDOWN_BACKEND" rename reach stretch >/dev/null

# --------------------------------------------------------------------------
# remove: the panel's `d`, definition-only
# --------------------------------------------------------------------------
assert_eq "$("$MARKDOWN_BACKEND" list | json_field canRemove)" "True"
pass "list advertises that this backend can undefine habits"

"$MARKDOWN_BACKEND" increment pushups >/dev/null
"$MARKDOWN_BACKEND" increment pushups >/dev/null

output="$("$MARKDOWN_BACKEND" remove pushups)"
assert_eq "$(printf '%s' "$output" | json_field name)" "pushups"
assert_eq "$(printf '%s' "$output" | json_field removed)" "True"
pass "remove prints the name that is no longer defined"

assert_not_contains "$(cat "$habits_file")" "- pushups | goal: 20"
assert_contains "$(cat "$habits_file")" "- pushups: 2"
pass "the definition goes and the logged counts stay"

assert_eq "$("$MARKDOWN_BACKEND" list | python3 -c 'import json,sys; print([h["name"] for h in json.load(sys.stdin)["habits"]])')" "['water', 'exercise', 'read', 'stretch']"
pass "the removed habit is no longer a chip"

output="$("$MARKDOWN_BACKEND" add pushups --goal 20)"
assert_eq "$(printf '%s' "$output" | json_field today)" "2"
pass "adding the habit back restores its history"

cp "$habits_file" "$WORK_DIR/before-refused-remove.md"

set +e
stderr_output="$("$MARKDOWN_BACKEND" remove nowhere 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "not defined"
pass "removing a habit that is not defined is refused"

set +e
stderr_output="$("$MARKDOWN_BACKEND" remove "bad:name" 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$stderr_output" "must not contain"
pass "a name with a forbidden character is refused by remove too"

assert_eq "$(diff "$WORK_DIR/before-refused-remove.md" "$habits_file" | wc -l)" "0"
pass "a refused remove leaves the file untouched"

"$MARKDOWN_BACKEND" remove pushups >/dev/null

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
# move: shift a habit left or right in ## Definitions
# --------------------------------------------------------------------------
cat >"$habits_file" <<'MARKDOWN'
# Habits

## Definitions

- water | goal: 8
- exercise | goal: 1
- read | goal: 1

## Log

### 2026-08-21
MARKDOWN

assert_eq "$("$MARKDOWN_BACKEND" list | json_field canReorder)" "True"
pass "list advertises that this backend can reorder habits"

"$MARKDOWN_BACKEND" move water right >/dev/null
assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.0.name)" "exercise"
assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.1.name)" "water"
pass "move right swaps a habit with its right neighbour"

"$MARKDOWN_BACKEND" move water left >/dev/null
assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.0.name)" "water"
pass "move left swaps a habit back left"

# --------------------------------------------------------------------------
# Concurrent HabitGrid processes serialize without losing updates
# --------------------------------------------------------------------------
cat >"$habits_file" <<'MARKDOWN'
# Habits

## Definitions

- water | goal: 8

## Log

### 2026-08-21
MARKDOWN

pids=()
for _ in $(seq 1 10); do
  "$MARKDOWN_BACKEND" increment water >/dev/null &
  pids+=("$!")
done
for pid in "${pids[@]}"; do
  wait "$pid"
done
assert_eq "$("$MARKDOWN_BACKEND" list | json_field habits.0.today)" "10"
pass "ten concurrent increment processes serialize with zero lost updates"

# --------------------------------------------------------------------------
# No temporary files are left in the (Syncthing-watched) directory
# --------------------------------------------------------------------------
leftovers="$(find "$HOME/vault" -name '.habitgrid-*' -o -name '*.tmp' | wc -l)"
assert_eq "$leftovers" "0"
pass "no temporary files are left beside the habit file"

finish
