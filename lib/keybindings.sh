#!/usr/bin/env bash
#
# The Super+Shift+H keybinding, as a managed block in the user's Hyprland
# config. Sourced by install.sh and uninstall.sh; exercised by
# tests/keybindings_test.sh.
#
# Omarchy has no way for a plugin to declare a keybinding: the manifest schema
# has no field for it, and `omarchy plugin add` deliberately never runs plugin
# code. Quickshell's GlobalShortcut would still need the same config line, plus
# it risks an appid collision with the other Quickshell clients on the box. So
# the only mechanism that works is the one the published plugins already use:
# append a sentinel-delimited block to ~/.config/hypr/bindings.lua that anyone
# can read, edit, or delete.
#
# Everything here is idempotent (the block is stripped and rewritten, never
# appended twice) and reversible (uninstall strips it back out, leaving the
# user's own edits untouched).

KEYBIND_KEYS="SUPER + SHIFT + H"
KEYBIND_DESCRIPTION="HabitGrid"
KEYBIND_COMMAND="omarchy-shell shell toggle io.github.blizl.habitgrid"

# SUPER (64) + SHIFT (1), the mask hyprctl reports for this combination.
KEYBIND_MODMASK=65
KEYBIND_KEY="h"

KEYBIND_MARK_BEGIN='-- >>> io.github.blizl.habitgrid keybinding (managed; removed by uninstall.sh) >>>'
KEYBIND_MARK_END='-- <<< io.github.blizl.habitgrid keybinding <<<'

keybindings_file() {
  printf '%s\n' "${HABITGRID_BINDINGS_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/hypr/bindings.lua}"
}

# Only touch a machine that actually has a Hyprland config to touch.
keybindings_supported() {
  local file="${1:-$(keybindings_file)}"
  [[ -d "$(dirname -- "$file")" ]]
}

keybindings_installed() {
  local file="${1:-$(keybindings_file)}"
  [[ -f "$file" ]] && grep -qF -- "$KEYBIND_MARK_BEGIN" "$file"
}

# Print what already owns Super+Shift+H, or nothing when it is free.
keybinding_conflict() {
  local file="${1:-$(keybindings_file)}"

  # The live compositor is the only reliable source: several stock bindings
  # are defined conditionally, so grepping the config alone can miss them.
  if [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] \
    && command -v hyprctl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    local description
    description="$(hyprctl binds -j 2>/dev/null \
      | jq -r --argjson mask "$KEYBIND_MODMASK" --arg key "$KEYBIND_KEY" \
        '[.[] | select(.modmask == $mask and (.key | ascii_downcase) == $key)]
         | first // empty | (.description // .arg // "bound")' 2>/dev/null || true)"
    if [[ -n "$description" ]]; then
      # Our own binding is not a conflict.
      case "$description" in *"$KEYBIND_DESCRIPTION"*) return 1 ;; esac
      printf '%s\n' "$description"
      return 0
    fi
    return 1
  fi

  # No live compositor (a test run, or a machine that is not logged in):
  # fall back to reading the config, ignoring our own managed block.
  [[ -f "$file" ]] || return 1
  # The key is matched as a fixed string -- "SUPER + SHIFT + H" is full of
  # regex metacharacters -- and only then is the line checked for being a bind.
  local without_block
  without_block="$(keybindings_without_block "$file")"
  if printf '%s\n' "$without_block" \
    | grep -F -- "(\"$KEYBIND_KEYS\"" \
    | grep -qE '^[[:space:]]*(o\.bind|o\.bind_toggle|hl\.bind)'; then
    printf 'a binding in %s\n' "$file"
    return 0
  fi
  return 1
}

keybindings_without_block() {
  local file="$1"
  awk -v begin="$KEYBIND_MARK_BEGIN" -v end="$KEYBIND_MARK_END" '
    $0 == begin { skip = 1; next }
    $0 == end   { skip = 0; next }
    !skip       { print }
  ' "$file"
}

# Write the block. Pass "true" as the second argument to unbind whatever holds
# the key first; without it a conflict is left alone.
keybindings_install() {
  local file="${1:-$(keybindings_file)}"
  local override="${2:-false}"

  mkdir -p -- "$(dirname -- "$file")"
  [[ -f "$file" ]] || : >"$file"

  # Strip first, then append: re-running the installer can never leave two
  # blocks behind.
  keybindings_remove "$file"

  {
    printf '\n%s\n' "$KEYBIND_MARK_BEGIN"
    if [[ "$override" == true ]]; then
      printf 'hl.unbind("%s")\n' "$KEYBIND_KEYS"
    fi
    printf 'o.bind("%s", "%s", "%s")\n' \
      "$KEYBIND_KEYS" "$KEYBIND_DESCRIPTION" "$KEYBIND_COMMAND"
    printf '%s\n' "$KEYBIND_MARK_END"
  } >>"$file"
}

keybindings_remove() {
  local file="${1:-$(keybindings_file)}"
  [[ -f "$file" ]] || return 0
  keybindings_installed "$file" || return 0

  local temp
  temp="$(mktemp)"
  keybindings_without_block "$file" >"$temp"
  # Drop the blank line we added above the block, so an install/uninstall
  # round-trip restores the file byte for byte.
  sed -i -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$temp"
  cat "$temp" >"$file"
  rm -f -- "$temp"
}

keybindings_reload() {
  [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] || return 0
  command -v hyprctl >/dev/null 2>&1 || return 0
  hyprctl reload >/dev/null 2>&1 || true
}
