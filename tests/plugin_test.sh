#!/usr/bin/env bash
#
# tests/plugin_test.sh - the things that stop the shell from loading us.
#
# Every rule checked here comes from Omarchy's own plugin validator
# (PluginRegistry.validateManifest and `omarchy plugin validate`).

set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/helpers/test_helper.sh"

echo "Running plugin_test.sh:"

manifest="$PLUGIN_DIR/manifest.json"
assert_file_exists "$manifest"

read_manifest() {
  python3 -c '
import json, sys
value = json.load(open(sys.argv[1]))
for part in sys.argv[2].split("."):
    value = value[int(part)] if part.isdigit() else value[part]
print(value)
' "$manifest" "$1"
}

assert_eq "$(read_manifest schemaVersion)" "1"
pass "schemaVersion is 1"

plugin_id="$(read_manifest id)"
assert_eq "$plugin_id" "io.github.blizl.habitgrid"
pass "the manifest declares the expected id"

# The shell only scans <plugins>/<id>/manifest.json, so the *installed*
# directory has to be named after the id. A git checkout can be called
# anything, which is why this checks the installer rather than $PWD.
assert_contains "$(cat "$PLUGIN_DIR/install.sh")" "PLUGIN_ID=\"$plugin_id\""
if [[ "$(basename "$(dirname "$PLUGIN_DIR")")" == "plugins" ]]; then
  assert_eq "$(basename "$PLUGIN_DIR")" "$plugin_id"
fi
pass "the plugin installs into a directory named after its id"

# The registry rejects any third-party id in the omarchy.* namespace.
assert_not_contains "$(read_manifest id)" "omarchy." "reserved namespace"
pass "the id is outside the reserved omarchy.* namespace"

assert_eq "$(read_manifest kinds.0)" "bar-widget"
assert_eq "$(read_manifest entryPoints.barWidget)" "BarWidget.qml"
pass "the bar-widget kind has its barWidget entry point"

assert_eq "$(read_manifest barWidget.defaultSection)" "center"
pass "defaultSection is centre, which the bar accepts"

for required in name version author license description; do
  value="$(read_manifest "$required")"
  [[ -n "$value" ]] || fail "manifest.$required must not be empty"
done
pass "the manifest carries name, version, author, license, description"

# --------------------------------------------------------------------------
# Entry points and the files around them
# --------------------------------------------------------------------------
assert_file_exists "$PLUGIN_DIR/BarWidget.qml"
assert_file_exists "$PLUGIN_DIR/Panel.qml"
assert_file_exists "$PLUGIN_DIR/ContributionGraph.qml"
assert_file_exists "$PLUGIN_DIR/DesignTokens.qml"
pass "every QML file the plugin loads is present"

# A symlink anywhere in the folder makes `omarchy plugin validate` refuse the
# plugin, which is why install.sh copies instead of linking.
symlinks="$(find "$PLUGIN_DIR" -type l | wc -l)"
assert_eq "$symlinks" "0"
pass "the plugin folder contains no symlinks"

for executable in bin/habitgrid bin/habitgrid-obsidian-markdown \
  bin/habitgrid-github-contributions bin/setup install.sh uninstall.sh \
  tests/run tests/fixtures/fake-backend; do
  [[ -x "$PLUGIN_DIR/$executable" ]] || fail "$executable must be executable"
done
pass "the CLIs, installers and test entry points are executable"

# The marketplace install is `omarchy plugin add` followed by this one script,
# so a rename here breaks the line printed on omarchyplugins.com.
assert_file_exists "$PLUGIN_DIR/bin/setup"
assert_contains "$(cat "$PLUGIN_DIR/README.md")" "bin/setup"
pass "the post-add setup entry point exists and is the one the README prints"

# --------------------------------------------------------------------------
# QML syntax
# --------------------------------------------------------------------------
if command -v qmllint >/dev/null 2>&1; then
  for qml_file in "$PLUGIN_DIR"/*.qml; do
    lint_output="$(qmllint "$qml_file" 2>&1 || true)"
    if echo "$lint_output" | grep -qE "Error:|error:"; then
      echo "$lint_output" >&2
      fail "qmllint reported errors in $(basename "$qml_file")"
    fi
  done
  pass "qmllint found no errors in the QML"
else
  echo "  - qmllint not installed, skipping QML lint"
fi

# Qt 6's qmllint can resolve qs.Ui / qs.Commons if it is shown a directory
# where `qs` maps to the shell, which turns the lint into a real type check:
# a typo'd property or a function that no longer exists fails here rather than
# the first time a user opens the panel.
QT6_QMLLINT=/usr/lib/qt6/bin/qmllint
SHELL_QML_ROOT=/usr/share/omarchy/shell
if [[ -x "$QT6_QMLLINT" && -d "$SHELL_QML_ROOT" ]]; then
  import_root="$(mktemp -d)"
  ln -s "$SHELL_QML_ROOT" "$import_root/qs"
  for qml_file in "$PLUGIN_DIR"/*.qml; do
    # Two warning classes are the whole codebase's house style rather than
    # our bugs: unqualified access to an outer id from inside a delegate, and
    # members of Style.font, which is a plain JS object the linter cannot see
    # into. Everything else is a real finding.
    findings="$("$QT6_QMLLINT" -I "$import_root" "$qml_file" 2>&1 \
      | grep -E '^(Error|Warning)' \
      | grep -v '\[unqualified\]' \
      | grep -v 'not found on type "QObject"' \
      | grep -vF 'QProcess::ExitStatus' || true)"
    if [[ -n "$findings" ]]; then
      printf '%s\n' "$findings" >&2
      rm -rf -- "$import_root"
      fail "qmllint (Qt 6) reported findings in $(basename "$qml_file")"
    fi
  done
  rm -rf -- "$import_root"
  pass "the QML type-checks against the real qs.Ui and qs.Commons modules"
else
  echo "  - Qt 6 qmllint or the shell QML root is missing, skipping type check"
fi

# --------------------------------------------------------------------------
# Omarchy's own validator, when we are running on an Omarchy box
# --------------------------------------------------------------------------
if command -v omarchy >/dev/null 2>&1; then
  validate_log="$(mktemp)"
  if omarchy plugin validate "$PLUGIN_DIR" >"$validate_log" 2>&1; then
    rm -f "$validate_log"
    pass "omarchy plugin validate accepts the plugin folder"
  else
    cat "$validate_log" >&2
    rm -f "$validate_log"
    fail "omarchy plugin validate rejected the plugin"
  fi
else
  echo "  - omarchy not installed, skipping manifest validation"
fi

finish
