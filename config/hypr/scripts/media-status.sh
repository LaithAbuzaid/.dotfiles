#!/usr/bin/env bash
set -euo pipefail

MAX_LEN="${1:-34}"
if ! [[ "$MAX_LEN" =~ ^[0-9]+$ ]] || [ "$MAX_LEN" -lt 10 ]; then
    MAX_LEN=34
fi

if ! command -v playerctl >/dev/null 2>&1; then
    printf '{"text":"","class":"stopped"}\n'
    exit 0
fi

STATUS="$(playerctl status 2>/dev/null || true)"
if [ "$STATUS" != "Playing" ] && [ "$STATUS" != "Paused" ]; then
    printf '{"text":"","class":"stopped"}\n'
    exit 0
fi

FULL_META="$(playerctl metadata --format '{{artist}} - {{title}}' 2>/dev/null || true)"
FULL_META="${FULL_META# - }"
[ -n "$FULL_META" ] || exit 0

META="$FULL_META"
if [ "${#META}" -gt "$MAX_LEN" ]; then
    META="${META:0:$((MAX_LEN - 1))}…"
fi

ICON="󰎈"
CLS="playing"
if [ "$STATUS" = "Paused" ]; then
    ICON="󰏤"
    CLS="paused"
fi

jq -cn --arg txt "$ICON $META" --arg tip "$STATUS: $FULL_META" --arg cls "$CLS" \
    '{text: $txt, tooltip: $tip, class: $cls}'
