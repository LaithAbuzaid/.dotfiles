#!/usr/bin/env bash
set -euo pipefail

MPC=(mpc -h 127.0.0.1 -p 6600)

ensure_mpd_running() {
    if "${MPC[@]}" status >/dev/null 2>&1; then
        return 0
    fi
    systemctl --user start mpd.service >/dev/null 2>&1 || true
    local i
    for ((i = 0; i < 30; i++)); do
        if "${MPC[@]}" status >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

cmd="${1:-}"
case "$cmd" in
    up)
        step="${2:-2}"
        "${MPC[@]}" volume "+${step}" >/dev/null 2>&1 || true
        ;;
    down)
        step="${2:-2}"
        "${MPC[@]}" volume "-${step}" >/dev/null 2>&1 || true
        ;;
    toggle)
        if ensure_mpd_running; then
            queue_len="$("${MPC[@]}" playlist 2>/dev/null | wc -l || true)"
            if [ "${queue_len:-0}" -eq 0 ]; then
                "${MPC[@]}" load MixOfAll >/dev/null 2>&1 || true
                "${MPC[@]}" random on >/dev/null 2>&1 || true
                "${MPC[@]}" play >/dev/null 2>&1 || true
            else
                "${MPC[@]}" toggle >/dev/null 2>&1 || true
            fi
        fi
        ;;
    next)
        "${MPC[@]}" next >/dev/null 2>&1 || true
        ;;
    prev)
        "${MPC[@]}" prev >/dev/null 2>&1 || true
        ;;
    *)
        echo "Usage: $0 {up [step]|down [step]|toggle|next|prev}" >&2
        exit 1
        ;;
esac

pkill -RTMIN+11 -x waybar 2>/dev/null || true
