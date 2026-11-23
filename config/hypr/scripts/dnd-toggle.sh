#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "--status" ]; then
    if makoctl mode 2>/dev/null | grep -qx 'dnd'; then
        printf '{"text":"󰂛","tooltip":"Notifications: Do Not Disturb (click to resume)","class":"dnd"}\n'
    else
        printf '{"text":"󰂚","tooltip":"Notifications: Active (click for DND)","class":"active"}\n'
    fi
    exit 0
fi

makoctl mode -t dnd >/dev/null 2>&1 || true
pkill -RTMIN+8 waybar >/dev/null 2>&1 || true
