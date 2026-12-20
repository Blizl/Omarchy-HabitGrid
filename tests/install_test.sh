#!/usr/bin/env bash
#
# tests/install_test.sh - omarchy/install.sh, against a throwaway destination.
#
# Skipped when the plugin is running from an installed copy, where the repo's
# install.sh is not next to us.

set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/helpers/test_helper.sh"

echo "Running install_test.sh:"

INSTALLER="$PLUGIN_DIR/install.sh"
assert_file_exists "$INSTALLER"

setup_work_dir

export HABITGRID_PLUGIN_DIR="$WORK_DIR/plugins/io.github.blizl.habitgrid"
export HABITGRID_CONFIG_DIR="$WORK_DIR/config/habitgrid"

# The keybinding has its own suite; keep this one to files on disk.
install_plugin() {
  bash "$INSTALLER" --skip-keybindings >"$1" 2>&1 \
    || { cat "$1" >&2; fail "install.sh failed"; }
}

install_plugin "$WORK_DIR/install.log"

assert_file_exists "$HABITGRID_PLUGIN_DIR/manifest.json"
assert_file_exists "$HABITGRID_PLUGIN_DIR/BarWidget.qml"
assert_file_exists "$HABITGRID_PLUGIN_DIR/Panel.qml"
assert_file_exists "$HABITGRID_PLUGIN_DIR/ContributionGraph.qml"
assert_file_exists "$HABITGRID_PLUGIN_DIR/lib/habitgrid_markdown.py"
pass "the plugin is copied into place"

[[ -x "$HABITGRID_PLUGIN_DIR/bin/habitgrid" ]] || fail "bin/habitgrid should be executable"
[[ -x "$HABITGRID_PLUGIN_DIR/bin/habitgrid-obsidian-markdown" ]] || fail "the backend should be executable"
pass "the installed CLIs are executable"

# install.sh copies, bin/setup makes runnable: a backend that lost its execute
# bit on the way leaves a panel that can only show errors.
for backend in obsidian-markdown github-contributions; do
  [[ -x "$HABITGRID_PLUGIN_DIR/bin/habitgrid-$backend" ]] \
    || fail "bin/habitgrid-$backend should be installed and executable"
done
[[ -x "$HABITGRID_PLUGIN_DIR/bin/setup" ]] || fail "bin/setup should be executable"
pass "every bundled backend is installed and executable"

assert_eq "$(find "$HABITGRID_PLUGIN_DIR" -type l | wc -l)" "0"
pass "the installed folder has no symlinks for the validator to reject"

assert_file_exists "$HABITGRID_CONFIG_DIR/config.json"
assert_contains "$(cat "$HABITGRID_CONFIG_DIR/config.json")" "obsidian-markdown"
pass "a default config is written on first install"

# The installed copy has to work where it landed, not only in the repo.
installed_backend="$("$HABITGRID_PLUGIN_DIR/bin/habitgrid" backend)"
assert_eq "$installed_backend" "$HABITGRID_PLUGIN_DIR/bin/habitgrid-obsidian-markdown"
pass "the installed front-end resolves the installed backend"

# --------------------------------------------------------------------------
# Running it twice changes nothing, and never clobbers a config
# --------------------------------------------------------------------------
printf '{ "backend": "mine" }\n' >"$HABITGRID_CONFIG_DIR/config.json"
stale="$HABITGRID_PLUGIN_DIR/OldPanel.qml"
printf 'stale\n' >"$stale"

install_plugin "$WORK_DIR/install2.log"

assert_eq "$(cat "$HABITGRID_CONFIG_DIR/config.json")" '{ "backend": "mine" }'
pass "an existing config is left alone"

assert_path_missing "$stale"
pass "files the plugin no longer ships are removed"

assert_file_exists "$HABITGRID_PLUGIN_DIR/manifest.json"
pass "the plugin is still complete after a reinstall"

finish
