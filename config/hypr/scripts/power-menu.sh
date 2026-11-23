#!/usr/bin/env bash
set -euo pipefail

THEME="$HOME/.config/rofi/power-menu.rasi"
STAMP_FILE="${XDG_RUNTIME_DIR:-/tmp}/hypr-power-menu.stamp"

# Debounce rapid duplicate hardware events (e.g. dual ACPI power-button devices)
NOW_MS="$(date +%s%3N)"
LAST_MS="$(cat "$STAMP_FILE" 2>/dev/null || echo 0)"
if [[ "$LAST_MS" =~ ^[0-9]+$ ]] && (( NOW_MS - LAST_MS < 300 )); then
    exit 0
fi
printf '%s\n' "$NOW_MS" > "$STAMP_FILE"

# Toggle off if power menu is already open
if pkill -f 'rofi.*power-menu\.rasi' 2>/dev/null; then
    exit 0
fi

# Close any other open Rofi overlay and wait briefly for grab release
if pgrep -x rofi >/dev/null 2>&1; then
    pkill -x rofi 2>/dev/null || true
    for _ in $(seq 1 20); do
        pgrep -x rofi >/dev/null 2>&1 || break
        sleep 0.05
    done
fi

CHOICE="$(printf '󰌾  Lock\n󰤄  Suspend\n󰍃  Logout\n󰜉  Reboot\n󰐥  Shutdown\n' | rofi -dmenu -i -p "Power" -theme "$THEME" || true)"

case "$CHOICE" in
    *Lock*)     hyprlock ;;
    *Suspend*)  systemctl suspend ;;
    *Logout*)   hyprctl dispatch exit ;;
    *Reboot*)   systemctl reboot ;;
    *Shutdown*) systemctl poweroff ;;
esac
