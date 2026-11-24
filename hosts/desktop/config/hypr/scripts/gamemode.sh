#!/usr/bin/env bash
# One-key competitive Game Mode toggle (Super + Shift + G)
set -euo pipefail

RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
STATE_FILE="$RUNTIME_DIR/hypr-gamemode.state"
PALETTE_JSON="$HOME/.config/hypr/themes/current/palette.json"

is_gamemode_on() {
    if command -v hyprctl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
        local anim_enabled
        anim_enabled="$(hyprctl getoption animations:enabled -j 2>/dev/null | jq -r '.int // empty' || true)"
        if [ "$anim_enabled" = "0" ]; then
            return 0
        elif [ "$anim_enabled" = "1" ]; then
            return 1
        fi
    fi
    [ -f "$STATE_FILE" ] && [ "$(cat "$STATE_FILE" 2>/dev/null || true)" = "1" ]
}

all_ok() {
    local out="$1"
    local line
    local saw_line=0
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [ -n "$line" ] || continue
        saw_line=1
        [ "$line" = "ok" ] || return 1
    done <<< "$out"
    [ "$saw_line" -eq 1 ]
}

apply_gamemode_on() {
    local batch_out
    batch_out="$(hyprctl --batch \
        "keyword animations:enabled 0 ; keyword decoration:blur:enabled 0 ; keyword decoration:shadow:enabled 0 ; keyword decoration:rounding 0 ; keyword general:gaps_in 0 ; keyword general:gaps_out 0 ; keyword general:border_size 1" \
        2>/dev/null || true)"

    if ! all_ok "$batch_out"; then
        hyprctl eval 'hl.config({ animations = { enabled = false }, decoration = { blur = { enabled = false }, shadow = { enabled = false }, rounding = 0 }, general = { gaps_in = 0, gaps_out = 0, border_size = 1 } })' >/dev/null 2>&1 || true
    fi

    printf '1\n' > "$STATE_FILE"
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -a "Game Mode" -u low "Game Mode ON" "Animations, blur, shadows, rounding & gaps disabled"
    fi
}

apply_gamemode_off() {
    local s_start="c81018" s_end="6b0f16" s_inact="3d0a0e" s_shadow="090708"
    if [ -f "$PALETTE_JSON" ] && command -v python3 >/dev/null 2>&1; then
        read -r s_start s_end s_inact s_shadow < <(
            python3 - "$PALETTE_JSON" <<'PY'
import json, sys
try:
    p = json.load(open(sys.argv[1], encoding="utf-8"))
    print(
        p.get("border_active_start", "#C81018").lstrip("#").lower(),
        p.get("border_active_end", "#6B0F16").lstrip("#").lower(),
        p.get("border_inactive", "#3D0A0E").lstrip("#").lower(),
        p.get("shadow_color", "#090708").lstrip("#").lower(),
    )
except Exception:
    print("c81018 6b0f16 3d0a0e 090708")
PY
        )
    fi

    local batch_out
    batch_out="$(hyprctl --batch \
        "keyword animations:enabled 1 ; keyword decoration:blur:enabled 0 ; keyword decoration:shadow:enabled 0 ; keyword decoration:rounding 6 ; keyword general:gaps_in 4 ; keyword general:gaps_out 6 ; keyword general:border_size 2" \
        2>/dev/null || true)"

    local lua_cfg
    lua_cfg="hl.config({ animations = { enabled = true }, decoration = { blur = { enabled = false }, shadow = { enabled = false, color = \"rgba(${s_shadow}ff)\" }, rounding = 6 }, general = { gaps_in = 4, gaps_out = 6, border_size = 2, col = { active_border = { colors = { \"rgba(${s_start}ff)\", \"rgba(${s_end}ff)\" }, angle = 45 }, inactive_border = \"rgba(${s_inact}ff)\" } }, group = { col = { border_active = \"rgba(${s_start}ff)\", border_inactive = \"rgba(${s_inact}ff)\" } } })"

    local eval_out
    eval_out="$(hyprctl eval "$lua_cfg" 2>/dev/null || true)"
    if [ "${eval_out//$'\n'/}" != "ok" ] || ! all_ok "$batch_out"; then
        hyprctl --batch \
            "keyword animations:enabled 1 ; keyword decoration:blur:enabled 0 ; keyword decoration:shadow:enabled 0 ; keyword decoration:rounding 6 ; keyword general:gaps_in 4 ; keyword general:gaps_out 6 ; keyword general:border_size 2 ; keyword general:col.active_border rgba(${s_start}ff) rgba(${s_end}ff) 45deg ; keyword general:col.inactive_border rgba(${s_inact}ff) ; keyword decoration:shadow:color rgba(${s_shadow}ff) ; keyword group:col.border_active rgba(${s_start}ff) ; keyword group:col.border_inactive rgba(${s_inact}ff)" \
            >/dev/null 2>&1 || true
    fi

    rm -f "$STATE_FILE"
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -a "Game Mode" -u low "Game Mode OFF" "Restored active theme visuals & borders"
    fi
}

if is_gamemode_on; then
    apply_gamemode_off
else
    apply_gamemode_on
fi
