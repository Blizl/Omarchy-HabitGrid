#!/usr/bin/env bash
#
# Remove HabitGrid.
#
#   ./uninstall.sh                    remove the keybinding and the plugin
#   ./uninstall.sh --keybinding-only  remove only the Super+Shift+H binding
#
# Your habit file and your config are never touched: the whole point of the
# markdown backend is that the data outlives the tool.

set -euo pipefail

PLUGIN_ID="io.github.blizl.habitgrid"
SOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

keybinding_only=false
for argument in "$@"; do
  case "$argument" in
    --keybinding-only) keybinding_only=true ;;
    -h | --help)
      sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "uninstall.sh: unknown option $argument" >&2
      exit 2
      ;;
  esac
done

source "$SOURCE_DIR/lib/keybindings.sh"

bindings_file="$(keybindings_file)"
if keybindings_installed "$bindings_file"; then
  keybindings_remove "$bindings_file"
  keybindings_reload
  echo "Removed the $KEYBIND_KEYS binding from $bindings_file."
else
  echo "No HabitGrid keybinding to remove."
fi

if [[ "$keybinding_only" == true ]]; then
  exit 0
fi

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
plugin_dir="${HABITGRID_PLUGIN_DIR:-$config_home/omarchy/plugins/$PLUGIN_ID}"

if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin disable "$PLUGIN_ID" >/dev/null 2>&1 || true
fi

# Refuse to delete the directory we are running from, so a clone-in-place
# install does not remove its own source tree.
if [[ "$SOURCE_DIR" == "$plugin_dir" ]]; then
  echo "This copy IS the installed plugin ($plugin_dir); delete it yourself if you"
  echo "really want it gone."
elif [[ -d "$plugin_dir" ]]; then
  rm -rf -- "$plugin_dir"
  echo "Removed $plugin_dir."
else
  echo "Nothing installed at $plugin_dir."
fi

echo "Your habit file and ~/.config/habitgrid/config.json were left alone."
