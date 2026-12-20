#!/usr/bin/env bash
#
# tests/keybindings_test.sh - the managed block in the user's Hyprland config.
#
# Everything here runs against a throwaway bindings.lua. HYPRLAND_INSTANCE_
# SIGNATURE is cleared so the conflict check takes its static path and never
# talks to the live compositor.

set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/helpers/test_helper.sh"

echo "Running keybindings_test.sh:"
setup_work_dir

unset HYPRLAND_INSTANCE_SIGNATURE || true
export HABITGRID_BINDINGS_FILE="$HOME/.config/hypr/bindings.lua"
mkdir -p -- "$(dirname -- "$HABITGRID_BINDINGS_FILE")"

source "$PLUGIN_DIR/lib/keybindings.sh"

ORIGINAL='-- My bindings

o.bind("SUPER + E", "Files", "nautilus")
o.bind("SUPER + SHIFT + G", "Signal", "signal-desktop")'

printf '%s\n' "$ORIGINAL" >"$HABITGRID_BINDINGS_FILE"
cp "$HABITGRID_BINDINGS_FILE" "$WORK_DIR/original.lua"

# --------------------------------------------------------------------------
# Installing
# --------------------------------------------------------------------------
assert_eq "$(keybindings_file)" "$HABITGRID_BINDINGS_FILE"
pass "the bindings file can be pointed somewhere safe"

keybindings_installed && fail "should not be installed yet"
pass "a fresh config has no managed block"

[[ -z "$(keybinding_conflict "$HABITGRID_BINDINGS_FILE" || true)" ]] \
  || fail "Super+Shift+H should be free in the fixture"
pass "an unused key reports no conflict"

keybindings_install "$HABITGRID_BINDINGS_FILE" false
keybindings_installed || fail "the block should be installed"
pass "install writes the managed block"

contents="$(cat "$HABITGRID_BINDINGS_FILE")"
assert_contains "$contents" 'o.bind("SUPER + SHIFT + H", "HabitGrid", "omarchy-shell shell toggle io.github.blizl.habitgrid")'
pass "the binding calls the shell's own toggle route"

assert_not_contains "$contents" "hl.unbind" "nothing was displaced, so nothing is unbound"
pass "no unbind is emitted when the key was free"

assert_contains "$contents" 'o.bind("SUPER + E", "Files", "nautilus")'
assert_contains "$contents" 'o.bind("SUPER + SHIFT + G", "Signal", "signal-desktop")'
pass "the user's own bindings are preserved"

# --------------------------------------------------------------------------
# Idempotency
# --------------------------------------------------------------------------
keybindings_install "$HABITGRID_BINDINGS_FILE" false
keybindings_install "$HABITGRID_BINDINGS_FILE" false
assert_eq "$(grep -c 'HabitGrid' "$HABITGRID_BINDINGS_FILE")" "1"
assert_eq "$(grep -cF -- "$KEYBIND_MARK_BEGIN" "$HABITGRID_BINDINGS_FILE")" "1"
pass "installing three times leaves exactly one block"

# --------------------------------------------------------------------------
# Our own block is not a conflict with itself
# --------------------------------------------------------------------------
[[ -z "$(keybinding_conflict "$HABITGRID_BINDINGS_FILE" || true)" ]] \
  || fail "our own managed block must not count as a conflict"
pass "the managed block is excluded from conflict detection"

# --------------------------------------------------------------------------
# Removal restores the file byte for byte
# --------------------------------------------------------------------------
keybindings_remove "$HABITGRID_BINDINGS_FILE"
keybindings_installed && fail "the block should be gone"
assert_eq "$(cat "$HABITGRID_BINDINGS_FILE")" "$(cat "$WORK_DIR/original.lua")"
pass "uninstall restores the file byte for byte"

keybindings_remove "$HABITGRID_BINDINGS_FILE"
pass "removing twice is harmless"

# --------------------------------------------------------------------------
# A key someone else owns
# --------------------------------------------------------------------------
printf '%s\n' 'o.bind("SUPER + SHIFT + H", "Hyprland docs", "xdg-open https://wiki.hypr.land")' \
  >"$HABITGRID_BINDINGS_FILE"

conflict="$(keybinding_conflict "$HABITGRID_BINDINGS_FILE" || true)"
[[ -n "$conflict" ]] || fail "an existing binding should be reported"
pass "a taken key is detected from the config"

keybindings_install "$HABITGRID_BINDINGS_FILE" true
assert_contains "$(cat "$HABITGRID_BINDINGS_FILE")" 'hl.unbind("SUPER + SHIFT + H")'
pass "--override-keybindings emits an unbind before the new binding"

# --------------------------------------------------------------------------
# A machine without Hyprland is left alone
# --------------------------------------------------------------------------
missing="$WORK_DIR/no-such-dir/bindings.lua"
keybindings_supported "$missing" && fail "a missing config dir is not supported"
assert_path_missing "$missing"
pass "no Hyprland config directory means no file is created"

# --------------------------------------------------------------------------
# install.sh drives all of the above
# --------------------------------------------------------------------------
export HABITGRID_PLUGIN_DIR="$WORK_DIR/plugins/io.github.blizl.habitgrid"
export HABITGRID_CONFIG_DIR="$WORK_DIR/config/habitgrid"
printf '%s\n' "$ORIGINAL" >"$HABITGRID_BINDINGS_FILE"

bash "$PLUGIN_DIR/install.sh" >"$WORK_DIR/install.log" 2>&1 \
  || { cat "$WORK_DIR/install.log" >&2; fail "install.sh failed"; }
assert_contains "$(cat "$HABITGRID_BINDINGS_FILE")" "HabitGrid"
assert_contains "$(cat "$WORK_DIR/install.log")" "Bound SUPER + SHIFT + H"
pass "install.sh adds the binding with no extra steps"

bash "$PLUGIN_DIR/install.sh" >/dev/null 2>&1
assert_eq "$(grep -c 'HabitGrid' "$HABITGRID_BINDINGS_FILE")" "1"
pass "install.sh stays idempotent about the binding"

bash "$PLUGIN_DIR/uninstall.sh" --keybinding-only >"$WORK_DIR/uninstall.log" 2>&1 \
  || { cat "$WORK_DIR/uninstall.log" >&2; fail "uninstall.sh failed"; }
assert_eq "$(cat "$HABITGRID_BINDINGS_FILE")" "$(cat "$WORK_DIR/original.lua")"
assert_file_exists "$HABITGRID_PLUGIN_DIR/manifest.json"
pass "uninstall.sh --keybinding-only restores the config and keeps the plugin"

printf '%s\n' "$ORIGINAL" >"$HABITGRID_BINDINGS_FILE"
bash "$PLUGIN_DIR/install.sh" --skip-keybindings >"$WORK_DIR/skip.log" 2>&1
assert_eq "$(cat "$HABITGRID_BINDINGS_FILE")" "$(cat "$WORK_DIR/original.lua")"
assert_contains "$(cat "$WORK_DIR/skip.log")" "Skipping the keybinding"
pass "--skip-keybindings leaves Hyprland config untouched"

finish
