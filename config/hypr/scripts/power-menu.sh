#!/usr/bin/env bash
set -euo pipefail

THEME="$HOME/.config/rofi/power-menu.rasi"

CHOICE="$(printf '󰌾  Lock\n󰤄  Suspend\n󰍃  Logout\n󰜉  Reboot\n󰐥  Shutdown\n' | rofi -dmenu -i -p "Power" -theme "$THEME" || true)"

case "$CHOICE" in
    *Lock*)     hyprlock ;;
    *Suspend*)  systemctl suspend ;;
    *Logout*)   hyprctl dispatch exit ;;
    *Reboot*)   systemctl reboot ;;
    *Shutdown*) systemctl poweroff ;;
esac
