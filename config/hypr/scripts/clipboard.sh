#!/usr/bin/env bash
set -euo pipefail

THEME="$HOME/.config/rofi/noir-crimson.rasi"
SELECTED="$(cliphist list | rofi -dmenu -i -p "Clipboard" -theme "$THEME" || true)"
if [ -n "$SELECTED" ]; then
    printf '%s\n' "$SELECTED" | cliphist decode | wl-copy
fi
