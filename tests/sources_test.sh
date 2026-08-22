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

finish
