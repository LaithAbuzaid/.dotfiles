#!/usr/bin/env bash
set -euo pipefail

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
LOCK_FILE="$RUNTIME_DIR/hypr-power-key-inhibit.lock"

# Resolve the Hyprland compositor PID for this instance (retry briefly on startup)
HYPR_SIG="${HYPRLAND_INSTANCE_SIGNATURE:-}"
HYPR_PID=""
for _ in $(seq 1 10); do
    if [ -n "$HYPR_SIG" ]; then
        HYPR_PID="$(hyprctl instances -j 2>/dev/null | jq -r --arg sig "$HYPR_SIG" '.[] | select(.instance == $sig) | .pid' | head -n1 || true)"
    fi
    if [ -z "$HYPR_PID" ]; then
        HYPR_PID="$(hyprctl instances -j 2>/dev/null | jq -r '.[0].pid // empty' || true)"
    fi
    if [ -n "$HYPR_PID" ] && kill -0 "$HYPR_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done

if [ -z "$HYPR_PID" ] || ! kill -0 "$HYPR_PID" 2>/dev/null; then
    exit 1
fi

# Keep flock as parent (do NOT pass -F) so the lock FD stays held for the
# full lifetime of systemd-inhibit + pidwait; exit 0 if already running.
exec flock -n -E 0 "$LOCK_FILE" \
    systemd-inhibit \
    --what=handle-power-key \
    --who="Hyprland" \
    --why="Power button opens power menu" \
    --mode=block \
    pidwait -p "$HYPR_PID"
