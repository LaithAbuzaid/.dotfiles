#!/usr/bin/env bash
set -euo pipefail

WALL="${1:-}"
if [ -z "$WALL" ] || [ ! -f "$WALL" ]; then
    exit 1
fi

CONF="$HOME/.config/hypr/hyprpaper.conf"

cat > "$CONF" <<EOF
# hyprpaper 0.8.4 configuration
splash = false
ipc = true

wallpaper {
    monitor =
    path = $WALL
    fit_mode = cover
}
EOF

printf '%s\n' "$WALL" > "$HOME/.cache/current_wallpaper"

if pgrep -x hyprpaper >/dev/null 2>&1 && command -v hyprctl >/dev/null 2>&1; then
    MONITORS="$(hyprctl monitors -j 2>/dev/null | jq -r '.[].name' || true)"
    APPLIED=0
    if [ -n "$MONITORS" ]; then
        while IFS= read -r mon; do
            [ -n "$mon" ] || continue
            if hyprctl hyprpaper wallpaper "$mon,$WALL,cover" >/dev/null 2>&1; then
                APPLIED=1
            fi
        done <<< "$MONITORS"
    fi
    if [ "$APPLIED" -eq 0 ]; then
        if ! hyprctl hyprpaper wallpaper ",$WALL,cover" >/dev/null 2>&1; then
            pkill -x hyprpaper || true
            hyprpaper >/dev/null 2>&1 &
            disown || true
        fi
    fi
else
    hyprpaper >/dev/null 2>&1 &
    disown || true
fi

if command -v notify-send >/dev/null 2>&1; then
    notify-send -a "Wallpaper" -i "$WALL" "Wallpaper Updated" "$(basename "$WALL")"
fi
