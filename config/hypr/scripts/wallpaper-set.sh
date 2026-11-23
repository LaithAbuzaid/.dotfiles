#!/usr/bin/env bash
set -euo pipefail

WALL="${1:-}"
if [ -z "$WALL" ] || [ ! -f "$WALL" ]; then
    exit 1
fi

exec "$HOME/.config/hypr/scripts/theme-switcher.sh" --set-wallpaper "$WALL" --notify
