#!/usr/bin/env bash
set -euo pipefail

MPC=(mpc -h 127.0.0.1 -p 6600)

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
        "${MPC[@]}" toggle >/dev/null 2>&1 || true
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
