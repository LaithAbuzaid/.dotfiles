#!/usr/bin/env bash
set -euo pipefail

WALL_DIR="$HOME/Desktop/Wallpaper"
THUMB_DIR="$HOME/.cache/hypr-wall-thumbs"
THEME="$HOME/.config/rofi/wallpaper-grid.rasi"

mkdir -p "$THUMB_DIR"

mapfile -d '' -t IMAGES < <(find "$WALL_DIR" -maxdepth 1 -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \) -print0 | sort -z)

if [ "${#IMAGES[@]}" -eq 0 ]; then
    command -v notify-send >/dev/null 2>&1 && notify-send -a "Wallpaper" "No wallpapers found" "$WALL_DIR is empty"
    exit 1
fi

ENTRIES=""
for img in "${IMAGES[@]}"; do
    base="$(basename "$img")"
    thumb="$THUMB_DIR/${base%.*}.png"
    if [ ! -f "$thumb" ] || [ "$img" -nt "$thumb" ]; then
        magick "$img" -auto-orient -thumbnail "280x158^" -gravity center -extent 280x158 "$thumb"
    fi
    ENTRIES+="${base}\0icon\x1f${thumb}\n"
done

if [ "${1:-}" = "--thumbs-only" ]; then
    echo "Generated/verified ${#IMAGES[@]} thumbnails in $THUMB_DIR"
    exit 0
fi

SELECTED="$(printf '%b' "$ENTRIES" | rofi -dmenu -i -show-icons -p "Wallpaper" -theme "$THEME" || true)"
if [ -n "$SELECTED" ] && [ -f "$WALL_DIR/$SELECTED" ]; then
    "$HOME/.config/hypr/scripts/wallpaper-set.sh" "$WALL_DIR/$SELECTED"
fi
