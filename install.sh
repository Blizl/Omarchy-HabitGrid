#!/usr/bin/env bash
#
# Install HabitGrid into the Omarchy shell from a clone of this repo.
#
# The short way is `omarchy plugin add` plus `bin/setup` (see the README); this
# is the manual road for a checkout you want to hack on. It copies the current
# source over whatever is already installed, removes files the plugin no longer
# ships, and then runs `bin/setup` for the config and the keybinding.
#
# Run it as often as you like: an existing config is kept, and the keybinding
# block is rewritten rather than appended a second time.
#
#   ./install.sh                     install, with the Super+Shift+H binding
#   ./install.sh --skip-keybindings  install without touching Hyprland config
#   ./install.sh --override-keybindings
#                                    take Super+Shift+H even if something owns it
#
# Environment overrides (used by the test suite):
#   HABITGRID_PLUGIN_DIR     where to install   (default ~/.config/omarchy/plugins/io.github.blizl.habitgrid)
#   HABITGRID_CONFIG_DIR     where the config lives (default ~/.config/habitgrid)
#   HABITGRID_BINDINGS_FILE  the Hyprland bindings file to edit
#
# Files are copied rather than symlinked on purpose: Omarchy's plugin validator
# rejects a plugin folder that contains symlinks, so a symlinked install would
# refuse to load.

set -euo pipefail

PLUGIN_ID="io.github.blizl.habitgrid"
SOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

skip_keybindings=false
override_keybindings=false
for argument in "$@"; do
  case "$argument" in
    --skip-keybindings) skip_keybindings=true ;;
    --override-keybindings) override_keybindings=true ;;
    -h | --help)
      sed -n '2,28p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "install.sh: unknown option $argument" >&2
      exit 2
      ;;
  esac
done

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
plugin_dir="${HABITGRID_PLUGIN_DIR:-$config_home/omarchy/plugins/$PLUGIN_ID}"

# ---------------------------------------------------------------------------
# 1. The plugin itself
# ---------------------------------------------------------------------------
if [[ "$SOURCE_DIR" == "$plugin_dir" ]]; then
  # Cloned straight into the plugins directory: there is nothing to copy.
  echo "Plugin is already in place at $plugin_dir"
else
  echo "Installing $PLUGIN_ID"
  echo "  from $SOURCE_DIR"
  echo "  into $plugin_dir"
  mkdir -p -- "$plugin_dir"

  # Copy every file the plugin ships. Compiled Python is skipped: it is build
  # output, and a .pyc from another interpreter version is only confusing.
  while IFS= read -r -d '' relative; do
    mkdir -p -- "$plugin_dir/$(dirname -- "$relative")"
    cp -f -- "$SOURCE_DIR/$relative" "$plugin_dir/$relative"
  done < <(cd -- "$SOURCE_DIR" && find . -type f -not -path '*/__pycache__/*' -not -path './.git/*' -print0)

  # Remove anything left over from an older version, so the shell cannot keep
  # loading a QML file this release no longer has.
  while IFS= read -r -d '' relative; do
    if [[ ! -f "$SOURCE_DIR/$relative" ]]; then
      rm -f -- "$plugin_dir/$relative"
    fi
  done < <(cd -- "$plugin_dir" && find . -type f -not -path '*/__pycache__/*' -not -path './.git/*' -print0)
  find "$plugin_dir" -mindepth 1 -type d -empty -delete
fi

# ---------------------------------------------------------------------------
# 2. Everything after the copy is the same work `omarchy plugin add` leaves to
#    bin/setup: executables, a first-run config, the keybinding, validation.
# ---------------------------------------------------------------------------
setup_arguments=()
[[ "$skip_keybindings" == true ]] && setup_arguments+=(--skip-keybindings)
[[ "$override_keybindings" == true ]] && setup_arguments+=(--override-keybindings)

chmod +x -- "$plugin_dir/bin/setup"
"$plugin_dir/bin/setup" ${setup_arguments+"${setup_arguments[@]}"}
