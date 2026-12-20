#!/usr/bin/env bash
#
# tests/sources_test.sh - several backends in one panel, and the year switcher.
#
# Everything runs against the fake backend and a scratch habit file, so the
# suite needs no network and no GitHub account.

set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/helpers/test_helper.sh"

echo "Running sources_test.sh:"
setup_work_dir

TODAY="2026-08-21"
HABITS="$HOME/vault/Habits.md"
STATE="$WORK_DIR/fake.state"

cat >"$HABITS" <<'MARKDOWN'
# Habits

## Definitions

- water | goal: 8
- read

## Log

### 2026-08-21

- water: 3

### 2025-06-02

- water: 5
- read: 1

### 2024-03-04

- read: 2
MARKDOWN

combined_config() {
  write_config <<EOF
{
  "sources": [
    { "backend": "obsidian-markdown", "file": "$HABITS" },
    { "backend": "$FAKE_BACKEND", "stateFile": "$STATE" }
  ]
}
EOF
}

# --------------------------------------------------------------------------
# The chip row is the union of every source
# --------------------------------------------------------------------------
combined_config
view="$("$HABITGRID" --date "$TODAY" view)"

assert_eq "$(printf '%s' "$view" | json_field habits.0.name)" "water"
assert_eq "$(printf '%s' "$view" | json_field habits.1.name)" "read"
assert_eq "$(printf '%s' "$view" | json_field habits.2.name)" "coffee"
assert_eq "$(printf '%s' "$view" | json_field habits.3.name)" "walk"
pass "chips are the union of both sources, in source order"

assert_eq "$(printf '%s' "$view" | json_field habits.0.source)" "0"
assert_eq "$(printf '%s' "$view" | json_field habits.2.source)" "1"
assert_eq "$(printf '%s' "$view" | json_field habits.2.backend)" "$FAKE_BACKEND"
pass "every chip carries the source that owns it"

assert_eq "$(printf '%s' "$view" | json_field selected)" "water"
assert_eq "$(printf '%s' "$view" | json_field selectedSource)" "0"
pass "the first habit of the first source is selected by default"

# --------------------------------------------------------------------------
# Selecting a chip from the second source
# --------------------------------------------------------------------------
view="$("$HABITGRID" --date "$TODAY" view --habit coffee --source 1)"
assert_eq "$(printf '%s' "$view" | json_field grid.habit)" "coffee"
assert_eq "$(printf '%s' "$view" | json_field selectedSource)" "1"
pass "selecting a chip renders that source's grid"

# --------------------------------------------------------------------------
# Increment routes to the owning backend
# --------------------------------------------------------------------------
assert_eq "$("$HABITGRID" --date "$TODAY" increment water --source 0)" "4"
assert_contains "$(cat "$HABITS")" "- water: 4"
pass "incrementing a markdown habit writes to the markdown file"

assert_eq "$("$HABITGRID" --date "$TODAY" increment coffee --source 1)" "1"
assert_contains "$(cat "$STATE")" "coffee=1"
assert_contains "$(cat "$HABITS")" "- water: 4"
pass "incrementing the other source writes to the other backend"

# Without --source the habit's owner is worked out from the data.
assert_eq "$("$HABITGRID" --date "$TODAY" increment coffee)" "2"
pass "increment finds the right source on its own"

# --------------------------------------------------------------------------
# A read-only source gets no writes
# --------------------------------------------------------------------------
readonly_backend="$WORK_DIR/readonly-backend"
cat >"$readonly_backend" <<'BACKEND'
#!/usr/bin/env bash
[[ "${1:-}" == list ]] || { echo "this backend is read-only" >&2; exit 1; }
echo '{"canIncrement": false, "habits":[{"name":"contributions","label":"@octocat","goal":null,"today":3,"history":{"2026-08-20":2}}]}'
BACKEND
chmod +x "$readonly_backend"

write_config <<EOF
{
  "sources": [
    { "backend": "obsidian-markdown", "file": "$HABITS" },
    { "backend": "$readonly_backend" }
  ]
}
EOF

view="$("$HABITGRID" --date "$TODAY" view)"
assert_eq "$(printf '%s' "$view" | json_field habits.0.canIncrement)" "True"
assert_eq "$(printf '%s' "$view" | json_field habits.2.canIncrement)" "False"
pass "canIncrement is reported per chip, not per panel"

assert_eq "$(printf '%s' "$view" | json_field habits.2.label)" "@octocat"
pass "a source can label its chip differently from the habit name"

view="$("$HABITGRID" --date "$TODAY" view --habit contributions --source 1)"
assert_eq "$(printf '%s' "$view" | json_field canIncrement)" "False"
pass "selecting a read-only chip turns the panel's +1 off"

set +e
message="$("$HABITGRID" --date "$TODAY" increment contributions 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$message" "read-only"
pass "incrementing a read-only chip explains itself"

# --------------------------------------------------------------------------
# One source failing must not take the other down
# --------------------------------------------------------------------------
write_config <<EOF
{
  "sources": [
    { "backend": "obsidian-markdown", "file": "$HABITS" },
    { "backend": "/nonexistent/backend" }
  ]
}
EOF

view="$("$HABITGRID" --date "$TODAY" view)"
assert_eq "$(printf '%s' "$view" | json_field habits.0.name)" "water"
assert_eq "$(printf '%s' "$view" | json_field grid.habit)" "water"
assert_contains "$(printf '%s' "$view" | json_field errors.0.message)" "backend not found"
assert_eq "$(printf '%s' "$view" | json_field errors.0.source)" "1"
pass "a broken source is reported without hiding the working one"

# --------------------------------------------------------------------------
# Too many sources is an error, never a silent truncation
# --------------------------------------------------------------------------
write_config <<EOF
{
  "sources": [
    { "backend": "obsidian-markdown", "file": "$HABITS" },
    { "backend": "$FAKE_BACKEND", "stateFile": "$STATE" },
    { "backend": "$FAKE_BACKEND", "stateFile": "$STATE" },
    { "backend": "$FAKE_BACKEND", "stateFile": "$STATE" },
    { "backend": "$FAKE_BACKEND", "stateFile": "$STATE" }
  ]
}
EOF

set +e
view="$("$HABITGRID" --date "$TODAY" view)"
set -e
assert_contains "$(printf '%s' "$view" | json_field error)" "at most 4"
pass "a fifth source is refused with a readable message"

# --------------------------------------------------------------------------
# Years
# --------------------------------------------------------------------------
write_config <<EOF
{ "sources": [ { "backend": "obsidian-markdown", "file": "$HABITS" } ] }
EOF

view="$("$HABITGRID" --date "$TODAY" view)"
assert_eq "$(printf '%s' "$view" | python3 -c 'import json,sys; print(json.load(sys.stdin)["years"])')" "[2025, 2024]"
pass "the stepper offers finished years that have data, newest first"

assert_eq "$(printf '%s' "$view" | json_field canLogToday)" "True"
pass "the default rolling view can be logged to"

view="$("$HABITGRID" --date "$TODAY" view --year 2025)"
assert_eq "$(printf '%s' "$view" | json_field year)" "2025"
assert_eq "$(printf '%s' "$view" | json_field canLogToday)" "False"
assert_eq "$(printf '%s' "$view" | json_field grid.todayColumn)" "-1"
pass "a past year is read-only and contains no today"

assert_eq "$(printf '%s' "$view" | json_field habits.0.total)" "5"
pass "stats cover the selected year only"

assert_eq "$("$MARKDOWN_BACKEND" --file "$HABITS" list --year 2024 \
  | python3 -c 'import json,sys; print(sorted(json.load(sys.stdin)["habits"][1]["history"]))')" "['2024-03-04']"
pass "the markdown backend filters history to the requested year"

# --------------------------------------------------------------------------
# A new habit goes to the source that can hold one
# --------------------------------------------------------------------------
# Runs last: it grows the habit list every assertion above counts on.
combined_config
view="$("$HABITGRID" --date "$TODAY" view)"
assert_eq "$(printf '%s' "$view" | json_field canAdd)" "True"
assert_eq "$(printf '%s' "$view" | json_field sources.0.canAdd)" "True"
assert_eq "$(printf '%s' "$view" | json_field sources.1.canAdd)" "False"
pass "canAdd is reported per source, and the panel's + needs only one of them"

assert_eq "$("$HABITGRID" --date "$TODAY" add stretch)" "stretch"
assert_contains "$(cat "$HABITS")" "- stretch"
assert_not_contains "$(cat "$STATE")" "stretch"
pass "add routes to the source that takes new habits, not to the first one"

# The markdown source listed second is still the one that can hold a habit.
write_config <<EOF
{
  "sources": [
    { "backend": "$FAKE_BACKEND", "stateFile": "$STATE" },
    { "backend": "obsidian-markdown", "file": "$HABITS" }
  ]
}
EOF
assert_eq "$("$HABITGRID" --date "$TODAY" add posture)" "posture"
assert_contains "$(cat "$HABITS")" "- posture"
pass "the writable source is found wherever it sits in the config"

set +e
message="$("$HABITGRID" --date "$TODAY" add nowhere --source 0 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_not_contains "$(cat "$HABITS")" "- nowhere"
pass "--source names the source, and a source that cannot add says so"

# --------------------------------------------------------------------------
# Removing goes to the source that HAS the habit
# --------------------------------------------------------------------------
# The config here is still [fake, markdown], so a remove that lands right has
# to have looked the habit up rather than taken the first writable source.
assert_eq "$("$HABITGRID" --date "$TODAY" remove posture)" "posture"
assert_not_contains "$(cat "$HABITS")" "- posture"
pass "remove finds the source that has the habit, wherever it sits"

# Chips preserve config order ([fake, markdown]), so source 0 of the view is
# the fake backend and source 1 is markdown.
view="$("$HABITGRID" --date "$TODAY" view)"
assert_eq "$(printf '%s' "$view" | json_field sources.0.canRemove)" "False"
assert_eq "$(printf '%s' "$view" | json_field sources.1.canRemove)" "True"
assert_eq "$(printf '%s' "$view" | json_field habits.0.canRemove)" "False"
assert_eq "$(printf '%s' "$view" | json_field habits.2.canRemove)" "True"
pass "canRemove is reported per source and per chip"

# Unlike canAdd -- which is about the panel, since a new habit has no source
# yet -- deleting is always about one habit, so the flag follows the selection.
assert_eq "$(printf '%s' "$view" | json_field selected)" "coffee"
assert_eq "$(printf '%s' "$view" | json_field canRemove)" "False"
assert_eq "$("$HABITGRID" --date "$TODAY" view --habit water --source 1 | json_field canRemove)" "True"
pass "the panel's canRemove is the selected habit's, not the whole panel's"

# --------------------------------------------------------------------------
# Retargeting goes to the source that HAS the habit, like removing
# --------------------------------------------------------------------------
assert_eq "$(printf '%s' "$view" | json_field sources.0.canSetGoal)" "False"
assert_eq "$(printf '%s' "$view" | json_field sources.1.canSetGoal)" "True"
assert_eq "$(printf '%s' "$view" | json_field habits.0.canSetGoal)" "False"
assert_eq "$(printf '%s' "$view" | json_field habits.2.canSetGoal)" "True"
assert_eq "$(printf '%s' "$view" | json_field canSetGoal)" "False"
assert_eq "$("$HABITGRID" --date "$TODAY" view --habit water --source 1 | json_field canSetGoal)" "True"
pass "canSetGoal is reported per source and per chip, and follows the selection"

assert_eq "$("$HABITGRID" --date "$TODAY" goal water 4)" "4"
assert_contains "$(cat "$HABITS")" "- water | goal: 4"
pass "goal finds the source that has the habit, wherever it sits"

set +e
message="$("$HABITGRID" --date "$TODAY" goal coffee 5 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$message" "cannot change goals"
pass "a habit whose source cannot retarget is left alone, with a reason"

# --------------------------------------------------------------------------
# Renaming goes to the source that HAS the habit, like retargeting
# --------------------------------------------------------------------------
assert_eq "$(printf '%s' "$view" | json_field sources.0.canRename)" "False"
assert_eq "$(printf '%s' "$view" | json_field sources.1.canRename)" "True"
assert_eq "$(printf '%s' "$view" | json_field habits.0.canRename)" "False"
assert_eq "$(printf '%s' "$view" | json_field habits.2.canRename)" "True"
assert_eq "$(printf '%s' "$view" | json_field canRename)" "False"
assert_eq "$("$HABITGRID" --date "$TODAY" view --habit water --source 1 | json_field canRename)" "True"
pass "canRename is reported per source and per chip, and follows the selection"

assert_eq "$("$HABITGRID" --date "$TODAY" rename water hydrate)" "hydrate"
assert_contains "$(cat "$HABITS")" "- hydrate | goal: 4"
assert_contains "$(cat "$HABITS")" "- hydrate: "
assert_not_contains "$(cat "$HABITS")" "- water"
pass "rename finds the source that has the habit, and the log follows the name"

"$HABITGRID" --date "$TODAY" rename hydrate water >/dev/null

set +e
message="$("$HABITGRID" --date "$TODAY" rename coffee decaf 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$message" "cannot rename habits"
assert_contains "$(cat "$STATE")" "coffee"
pass "a habit whose source cannot rename is left alone, with a reason"

set +e
message="$("$HABITGRID" --date "$TODAY" rename nowhere somewhere 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$message" "no source has a habit called nowhere"
pass "a rename with no source to go to says which name it could not find"

set +e
message="$("$HABITGRID" --date "$TODAY" remove coffee 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$message" "cannot remove habits"
assert_contains "$(cat "$STATE")" "coffee"
pass "a habit whose source cannot remove is left alone, with a reason"

set +e
message="$("$HABITGRID" --date "$TODAY" remove water --source 0 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$(cat "$HABITS")" "- water"
pass "--source names the source, and the wrong one cannot delete another's habit"

finish
