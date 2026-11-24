#!/usr/bin/env bash
set -euo pipefail

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
STATE_FILE="$RUNTIME_DIR/hypr-gamemode.state"

if [ -f "$STATE_FILE" ] && [ "$(cat "$STATE_FILE" 2>/dev/null || true)" = "1" ]; then
    printf '{"text":"󰊴 GAME","tooltip":"Game Mode Active (click or Super+Shift+G to disable)","class":"active"}\n'
fi
