#!/usr/bin/env bash
#
# Install HabitGrid into the Omarchy shell.
#
# Run it as often as you like: it copies the current source over whatever is
# already installed, removes files the plugin no longer ships, leaves an
# existing config alone, and rewrites its keybinding block rather than
# appending a second one.
#
#   ./install.sh                     install, with the Super+Shift+H binding
#   ./install.sh --skip-keybindings  install without touching Hyprland config
#   ./install.sh --override-keybindings
#                                    take Super+Shift+H even if something owns it
#
# Environment overrides (used by the test suite):
#   HABITGRID_PLUGIN_DIR     where to install   (default ~/.config/omarchy/plugins/vliang.habitgrid)
#   HABITGRID_CONFIG_DIR     where the config lives (default ~/.config/habitgrid)
#   HABITGRID_BINDINGS_FILE  the Hyprland bindings file to edit
#
# Files are copied rather than symlinked on purpose: Omarchy's plugin validator
# rejects a plugin folder that contains symlinks, so a symlinked install would
# refuse to load.

set -euo pipefail

PLUGIN_ID="vliang.habitgrid"
SOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

skip_keybindings=false
override_keybindings=false
for argument in "$@"; do
  case "$argument" in
    --skip-keybindings) skip_keybindings=true ;;
    --override-keybindings) override_keybindings=true ;;
    -h | --help)
      sed -n '2,26p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "install.sh: unknown option $argument" >&2
      exit 2
      ;;
  esac
done

source "$SOURCE_DIR/lib/keybindings.sh"

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
plugin_dir="${HABITGRID_PLUGIN_DIR:-$config_home/omarchy/plugins/$PLUGIN_ID}"
config_dir="${HABITGRID_CONFIG_DIR:-$config_home/habitgrid}"
config_file="$config_dir/config.json"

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

chmod +x -- \
  "$plugin_dir/bin/habitgrid" \
  "$plugin_dir/bin/habitgrid-obsidian-markdown" \
  "$plugin_dir/install.sh" \
  "$plugin_dir/uninstall.sh" \
  "$plugin_dir/tests/run" \
  "$plugin_dir/tests/fixtures/fake-backend"

# ---------------------------------------------------------------------------
# 2. A first-run config, written only when there is nothing to preserve
# ---------------------------------------------------------------------------
if [[ -f "$config_file" ]]; then
  echo "Keeping existing config at $config_file"
else
  mkdir -p -- "$config_dir"
  cat >"$config_file" <<'JSON'
{
  "backend": "obsidian-markdown",
  "backends": {
    "obsidian-markdown": {
      "file": "~/Obsidian/2026_Notes_Sync/Habits.md"
    }
  },
  "palette": "github",
  "sync": {
    "pullIntervalSeconds": 30,
    "pushMode": "immediate"
  }
}
JSON
  echo "Wrote a default config to $config_file"
fi

# ---------------------------------------------------------------------------
# 3. The keybinding
# ---------------------------------------------------------------------------
bindings_file="$(keybindings_file)"

if [[ "$skip_keybindings" == true ]]; then
  echo "Skipping the keybinding (--skip-keybindings)."
elif ! keybindings_supported "$bindings_file"; then
  echo "No Hyprland config directory, so no keybinding was added."
else
  conflict="$(keybinding_conflict "$bindings_file" || true)"
  if [[ -n "$conflict" && "$override_keybindings" != true ]]; then
    echo "NOT binding $KEYBIND_KEYS: it is already taken by $conflict."
    echo "Re-run with --override-keybindings to take it anyway, or add your own:"
    echo "  o.bind(\"<your keys>\", \"$KEYBIND_DESCRIPTION\", \"$KEYBIND_COMMAND\")"
  else
    if [[ -n "$conflict" ]]; then
      echo "Taking $KEYBIND_KEYS from $conflict (--override-keybindings)."
    fi
    keybindings_install "$bindings_file" "$override_keybindings"
    keybindings_reload
    echo "Bound $KEYBIND_KEYS to HabitGrid in $bindings_file."
    echo "  Remove it any time with ./uninstall.sh --keybinding-only,"
    echo "  or by deleting the marked block from that file."
  fi
fi

# ---------------------------------------------------------------------------
# 4. Tell the shell about it
# ---------------------------------------------------------------------------
if command -v omarchy >/dev/null 2>&1; then
  omarchy plugin validate "$plugin_dir"
fi

cat <<EOF

Installed. To put it on the bar:

  omarchy plugin enable $PLUGIN_ID center

The shell reloads plugins by itself when files under
~/.config/omarchy/plugins/ change; force it with:

  omarchy-shell shell rescanPlugins
EOF
