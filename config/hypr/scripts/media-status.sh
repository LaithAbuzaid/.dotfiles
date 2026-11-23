#!/usr/bin/env bash
set -euo pipefail

if ! command -v playerctl >/dev/null 2>&1; then
    printf '{"text":"","class":"stopped"}\n'
    exit 0
fi

STATUS="$(playerctl status 2>/dev/null || true)"
if [ "$STATUS" != "Playing" ] && [ "$STATUS" != "Paused" ]; then
    printf '{"text":"","class":"stopped"}\n'
    exit 0
fi

META="$(playerctl metadata --format '{{artist}} - {{title}}' 2>/dev/null || true)"
META="${META# - }"
[ -n "$META" ] || exit 0

if [ "${#META}" -gt 34 ]; then
    META="${META:0:33}…"
fi

ICON="󰎈"
CLS="playing"
if [ "$STATUS" = "Paused" ]; then
    ICON="󰏤"
    CLS="paused"
fi

jq -cn --arg txt "$ICON $META" --arg tip "$STATUS: $META" --arg cls "$CLS" \
    '{text: $txt, tooltip: $tip, class: $cls}'
