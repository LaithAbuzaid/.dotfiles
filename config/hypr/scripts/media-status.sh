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

CACHE_FILE="/tmp/waybar-media-${USER:-$(id -u)}.cache"
CACHE_TTL=2
STATUS=""
FULL_META=""
CACHE_HIT=0

if [ -r "$CACHE_FILE" ]; then
    mtime="$(stat -c %Y "$CACHE_FILE" 2>/dev/null || echo 0)"
    if [ "$mtime" -gt 0 ] && (( EPOCHSECONDS - mtime < CACHE_TTL )); then
        {
            IFS= read -r STATUS || true
            IFS= read -r FULL_META || true
        } < "$CACHE_FILE"
        CACHE_HIT=1
    fi
fi

if [ "$CACHE_HIT" -eq 0 ]; then
    STATUS="$(playerctl status 2>/dev/null || true)"
    if [ "$STATUS" = "Playing" ] || [ "$STATUS" = "Paused" ]; then
        FULL_META="$(playerctl metadata --format '{{artist}} - {{title}}' 2>/dev/null || true)"
        FULL_META="${FULL_META# - }"
    fi
    tmp_file="${CACHE_FILE}.$$.tmp"
    if (umask 077 && printf '%s\n%s\n' "$STATUS" "$FULL_META" > "$tmp_file"); then
        mv -f "$tmp_file" "$CACHE_FILE" 2>/dev/null || rm -f "$tmp_file"
    else
        rm -f "$tmp_file"
    fi
fi

if [ "$STATUS" != "Playing" ] && [ "$STATUS" != "Paused" ] || [ -z "$FULL_META" ]; then
    printf '{"text":"","class":"stopped"}\n'
    exit 0
fi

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
