#!/usr/bin/env bash
#
# tests/frontend_test.sh - bin/habitgrid against the config and the contract.
#
# The point of most of this file is genericity: the panel-facing layer is
# driven here by tests/fixtures/fake-backend, a bash script that has never
# heard of markdown, and everything still works.

set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/helpers/test_helper.sh"

echo "Running frontend_test.sh:"
setup_work_dir

TODAY="2026-08-21"

# --------------------------------------------------------------------------
# Defaults with no config file at all
# --------------------------------------------------------------------------
assert_eq "$("$HABITGRID" backend)" "$MARKDOWN_BACKEND"
pass "with no config the bundled markdown backend is used"

config_output="$("$HABITGRID" config)"
assert_contains "$config_output" "missing, using defaults"
assert_contains "$config_output" "pull every    30s"
assert_contains "$config_output" "push mode     immediate"
pass "config reports the defaults"

# --------------------------------------------------------------------------
# A custom backend, named by absolute path
# --------------------------------------------------------------------------
state_file="$WORK_DIR/fake.state"
write_config <<EOF
{
  "backend": "$FAKE_BACKEND",
  "backends": {
    "$FAKE_BACKEND": { "stateFile": "$state_file" }
  },
  "sync": { "pullIntervalSeconds": 7 }
}
EOF

assert_eq "$("$HABITGRID" backend)" "$FAKE_BACKEND"
pass "a backend given as a path is used as-is"

view="$("$HABITGRID" --date "$TODAY" view)"
assert_eq "$(printf '%s' "$view" | json_field habits.0.name)" "coffee"
assert_eq "$(printf '%s' "$view" | json_field habits.1.name)" "walk"
pass "view lists the habits a non-markdown backend reported"

assert_eq "$(printf '%s' "$view" | json_field error)" ""
assert_eq "$(printf '%s' "$view" | json_field sync.pullIntervalSeconds)" "7"
pass "view carries the sync settings through to the panel"

assert_eq "$(printf '%s' "$view" | json_field selected)" "coffee"
assert_eq "$(printf '%s' "$view" | json_field grid.habit)" "coffee"
pass "the first habit is selected by default"

assert_eq "$("$HABITGRID" --date "$TODAY" view --habit walk | json_field grid.habit)" "walk"
pass "--habit chooses which grid is built"

# The fake backend reports yesterday=1 for every habit, so the display layer
# should see a streak even though today is still zero.
assert_eq "$(printf '%s' "$view" | json_field habits.0.streak)" "1"
pass "streaks are computed from the backend's history"

weeks="$(printf '%s' "$view" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["grid"]["weeks"]))')"
assert_eq "$weeks" "53"
pass "the grid has 53 week columns"

# --------------------------------------------------------------------------
# Incrementing through a foreign backend
# --------------------------------------------------------------------------
assert_eq "$("$HABITGRID" --date "$TODAY" increment coffee)" "1"
assert_eq "$("$HABITGRID" --date "$TODAY" increment coffee)" "2"
pass "increment returns the new count from a non-markdown backend"

assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field habits.0.count)" "2"
pass "the increment is visible in the next view"

# goal 3, count 2 -> ceil(4*2/3) = 3
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field grid.weeks.52.5.level)" "3"
pass "today's square is levelled against the backend's goal"

set +e
increment_error="$("$HABITGRID" --date "$TODAY" increment nope 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$increment_error" "no such habit"
pass "the backend's error message reaches the user"

# --------------------------------------------------------------------------
# Backend options really do arrive as HABITGRID_OPT_* variables
# --------------------------------------------------------------------------
probe="$WORK_DIR/probe-backend"
cat >"$probe" <<'PROBE'
#!/usr/bin/env bash
echo "{\"habits\":[{\"name\":\"$HABITGRID_OPT_SOME_KEY\",\"goal\":1,\"today\":$HABITGRID_OPT_COUNT,\"history\":{}}]}"
PROBE
chmod +x "$probe"

write_config <<EOF
{
  "backend": "$probe",
  "backends": { "$probe": { "someKey": "echoed", "count": 4 } }
}
EOF

assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field habits.0.name)" "echoed"
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field habits.0.count)" "4"
pass "camelCase options arrive as HABITGRID_OPT_SOME_KEY"

# --------------------------------------------------------------------------
# canIncrement: how a read-only backend hides the +1 button
# --------------------------------------------------------------------------
readonly_backend="$WORK_DIR/readonly-backend"
cat >"$readonly_backend" <<'BACKEND'
#!/usr/bin/env bash
[[ "${1:-}" == list ]] || { echo "read-only" >&2; exit 1; }
echo '{"canIncrement": false, "habits":[{"name":"contributions","goal":null,"today":3,"history":{}}]}'
BACKEND
chmod +x "$readonly_backend"

write_config <<EOF
{ "backend": "$readonly_backend" }
EOF
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field canIncrement)" "False"
pass "a backend can declare itself read-only"

write_config <<EOF
{
  "backend": "$FAKE_BACKEND",
  "backends": { "$FAKE_BACKEND": { "stateFile": "$state_file" } }
}
EOF
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field canIncrement)" "True"
pass "a backend that says nothing is assumed to accept writes"

# --------------------------------------------------------------------------
# The bundled GitHub backend, served entirely from a seeded cache so the test
# suite never touches the network
# --------------------------------------------------------------------------
export XDG_CACHE_HOME="$WORK_DIR/cache"
mkdir -p "$XDG_CACHE_HOME/habitgrid"
cat >"$XDG_CACHE_HOME/habitgrid/github-fixtureuser.json" <<EOF
{"fetchedAt": $(date +%s), "counts": {"2026-08-20": 4, "2026-08-21": 9}}
EOF

write_config <<EOF
{
  "backend": "github-contributions",
  "backends": { "github-contributions": { "username": "fixtureuser", "minRefreshSeconds": 99999 } }
}
EOF

view="$("$HABITGRID" --date "$TODAY" view)"
assert_eq "$(printf '%s' "$view" | json_field error)" ""
assert_eq "$(printf '%s' "$view" | json_field habits.0.name)" "contributions"
assert_eq "$(printf '%s' "$view" | json_field habits.0.count)" "9"
assert_eq "$(printf '%s' "$view" | json_field canIncrement)" "False"
pass "the GitHub backend renders a cached calendar with no network"

assert_eq "$(printf '%s' "$view" | json_field habits.0.goal)" "0"
pass "GitHub contributions have no goal, so the ramp scales to the user"

set +e
gh_error="$("$HABITGRID" --date "$TODAY" increment contributions 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$gh_error" "read-only"
pass "incrementing GitHub contributions is refused with a clear reason"

# --------------------------------------------------------------------------
# Broken backends degrade into an error the panel can draw
# --------------------------------------------------------------------------
write_config <<EOF
{ "backend": "/nonexistent/backend" }
EOF
set +e
view="$("$HABITGRID" --date "$TODAY" view)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$(printf '%s' "$view" | json_field error)" "backend not found"
assert_eq "$(printf '%s' "$view" | json_field grid)" "None"
pass "a missing backend yields valid JSON with an error"

failing="$WORK_DIR/failing-backend"
printf '#!/usr/bin/env bash\necho "the vault is on fire" >&2\nexit 3\n' >"$failing"
chmod +x "$failing"
write_config <<EOF
{ "backend": "$failing" }
EOF
set +e
view="$("$HABITGRID" --date "$TODAY" view)"
set -e
assert_eq "$(printf '%s' "$view" | json_field error)" "the vault is on fire"
pass "a failing backend's stderr becomes the panel's error"

garbage="$WORK_DIR/garbage-backend"
printf '#!/usr/bin/env bash\necho "not json at all"\n' >"$garbage"
chmod +x "$garbage"
write_config <<EOF
{ "backend": "$garbage" }
EOF
set +e
view="$("$HABITGRID" --date "$TODAY" view)"
set -e
assert_contains "$(printf '%s' "$view" | json_field error)" "invalid JSON"
pass "a backend printing nonsense is reported, not crashed on"

# --------------------------------------------------------------------------
# A broken config still leaves a usable plugin
# --------------------------------------------------------------------------
write_config <<'EOF'
{ this is not json
EOF
assert_eq "$("$HABITGRID" backend)" "$MARKDOWN_BACKEND"
assert_contains "$("$HABITGRID" config)" "not valid JSON"
pass "a broken config falls back to defaults with a warning"

# --------------------------------------------------------------------------
# The markdown backend through the front-end, on a scratch vault
# --------------------------------------------------------------------------
write_config <<EOF
{
  "backend": "obsidian-markdown",
  "backends": { "obsidian-markdown": { "file": "$HOME/vault/Habits.md" } }
}
EOF

assert_eq "$("$HABITGRID" --date "$TODAY" increment water)" "1"
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field habits.0.count)" "1"
assert_contains "$(cat "$HOME/vault/Habits.md")" "- water: 1"
pass "the default backend works through the same front-end"

listing="$("$HABITGRID" --date "$TODAY" list)"
assert_contains "$listing" "water"
assert_contains "$listing" "streak 1"
pass "list prints a readable table"

assert_eq "$("$HABITGRID" --date "$TODAY" decrement water)" "0"
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field habits.0.count)" "0"
pass "decrement works through the front-end"

# --------------------------------------------------------------------------
# The palette reaches the panel
# --------------------------------------------------------------------------
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field palette)" "github"
assert_contains "$("$HABITGRID" config)" "palette       github"
pass "the palette defaults to github"

write_config <<EOF
{
  "backend": "obsidian-markdown",
  "backends": { "obsidian-markdown": { "file": "$HOME/vault/Habits.md" } },
  "palette": "theme"
}
EOF
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field palette)" "theme"
pass "palette: theme is passed through to the panel"

write_config <<EOF
{ "backend": "obsidian-markdown", "palette": "solarized" }
EOF
assert_eq "$("$HABITGRID" --date "$TODAY" view | json_field palette)" "github"
assert_contains "$("$HABITGRID" config)" "warning"
pass "an unknown palette falls back to github with a warning"

# --------------------------------------------------------------------------
# decrement is optional: a backend without it fails loudly, not silently
# --------------------------------------------------------------------------
write_config <<EOF
{
  "backend": "$FAKE_BACKEND",
  "backends": { "$FAKE_BACKEND": { "stateFile": "$state_file" } }
}
EOF
set +e
missing_verb="$("$HABITGRID" --date "$TODAY" decrement coffee 2>&1 >/dev/null)"
status=$?
set -e
assert_exit_code 1 "$status"
assert_contains "$missing_verb" "usage"
pass "a backend without decrement reports the error instead of pretending"

finish
