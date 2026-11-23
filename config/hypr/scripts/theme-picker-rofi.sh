#!/usr/bin/env bash
set -euo pipefail

THEME_RASI="$HOME/.config/rofi/theme-picker.rasi"
SWITCHER="$HOME/.config/hypr/scripts/theme-switcher.sh"

# Toggle off if already open
if pkill -f 'rofi.*theme-picker\.rasi' 2>/dev/null; then
    exit 0
fi

# Close any other open Rofi overlay and wait briefly for grab release
if pgrep -x rofi >/dev/null 2>&1; then
    pkill -x rofi 2>/dev/null || true
    for _ in $(seq 1 20); do
        pgrep -x rofi >/dev/null 2>&1 || break
        sleep 0.05
    done
fi

PICK_DATA="$(
    python3 - <<'PY'
import html
import json
import os
from pathlib import Path

ORDER = [
    "noir-obsidian-crimson",
    "catppuccin-mocha",
    "abyssal-void",
    "ashen-monochrome",
    "nature-green",
    "cyberpunk",
]

home = Path.home()
cfg_home = Path(os.environ.get("XDG_CONFIG_HOME") or (home / ".config"))
state_home = Path(os.environ.get("XDG_STATE_HOME") or (home / ".local/state"))
palettes_dir = cfg_home / "hypr/themes/palettes"
state_file = state_home / "hypr-theme/state.json"

active = ORDER[0]
if state_file.is_file():
    try:
        active = json.loads(state_file.read_text(encoding="utf-8")).get("active_theme", ORDER[0])
    except Exception:
        pass

def expand(raw: str) -> Path:
    return home / raw[2:] if raw.startswith("~/") else Path(raw).expanduser()

exts = {".png", ".jpg", ".jpeg", ".webp"}
rows = []
ids = []
selected_idx = 0

for idx, tid in enumerate(ORDER):
    pfile = palettes_dir / f"{tid}.json"
    if not pfile.is_file():
        continue
    pal = json.loads(pfile.read_text(encoding="utf-8"))
    wdir = expand(pal["wallpaper_dir"])
    wcount = sum(1 for e in wdir.iterdir() if e.is_file() and e.suffix.lower() in exts) if wdir.is_dir() else 0

    is_active = tid == active
    if is_active:
        selected_idx = len(ids)

    swatch = pal["accent_primary"]
    fg = pal["text_primary"]
    muted = pal["text_muted"]
    sec = pal["text_secondary"]
    bright = pal["accent_bright"]

    name_esc = html.escape(pal["display_name"].ljust(24))
    tag_esc = html.escape(pal["tagline"])
    badge = f"  <span foreground='{bright}' weight='bold'>✓</span>" if is_active else ""

    row = (
        f"<span foreground='{swatch}'>●</span>  "
        f"<span foreground='{fg}' weight='bold'>{name_esc}</span> "
        f"<span foreground='{muted}'>{tag_esc}</span> "
        f"<span foreground='{sec}'>({wcount})</span>"
        f"{badge}"
    )
    rows.append(row)
    ids.append(tid)

print(selected_idx)
print("\x1e".join(ids))
for r in rows:
    print(r)
PY
)"

SELECTED_ROW="$(printf '%s\n' "$PICK_DATA" | sed -n '1p')"
IDS_LINE="$(printf '%s\n' "$PICK_DATA" | sed -n '2p')"
ROWS_TEXT="$(printf '%s\n' "$PICK_DATA" | tail -n +3)"

IFS=$'\x1e' read -r -a THEME_IDS <<< "$IDS_LINE"

CHOICE_IDX="$(
    printf '%s\n' "$ROWS_TEXT" | rofi -dmenu -i -markup-rows -no-custom \
        -format i -selected-row "$SELECTED_ROW" \
        -p "󰏘 Theme" \
        -theme "$THEME_RASI" || true
)"

if [[ "$CHOICE_IDX" =~ ^[0-9]+$ ]] && [ "$CHOICE_IDX" -lt "${#THEME_IDS[@]}" ]; then
    exec "$SWITCHER" "${THEME_IDS[$CHOICE_IDX]}" --notify
fi
