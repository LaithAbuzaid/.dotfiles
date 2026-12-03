#!/usr/bin/env bash
set -euo pipefail

BACKEND="$HOME/.config/hypr/scripts/media_backend.py"

if [[ "${1:-}" == "--action" ]]; then
    exec python3 "$BACKEND" action "${2:-play-pause}"
fi

exec python3 "$BACKEND" waybar "${1:-34}"
